import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:quds_office_engine/quds_office_engine.dart';

import '../core/virtual_viewport.dart';
import '../core/viewport_scroll_motion.dart';
import '../embed/office_context_menu.dart';
import '../embed/office_theme.dart';
import '../proofing/word_proofing_findings.dart';
import '../ui_components/office_chrome.dart';
import '../visual/paint_office_visual.dart';
import '../visual/paint_drawing_line.dart';
import '../editor_slide/transform_handles.dart';
import 'caret_engine.dart';
import 'office_ruler.dart';
import 'page_cell_index.dart';
import 'page_text_hit_index.dart';
import 'paint_equation.dart';
import 'paint_run_text.dart';
import 'proofing_geometry.dart';

/// Class WordCanvas.
class WordCanvas extends LeafRenderObjectWidget {
  /// WordCanvas API.
  const WordCanvas({
    super.key,
    required this.document,
    required this.laidOut,
    required this.caret,
    this.viewport,
    this.config = const OfficeSurfaceConfig(),
    this.hasFocus = false,
    this.semanticsLabel = '',
    this.semanticsValue = '',
    this.selectedVisual,
    this.selectedFrame,
    this.editingFrame = false,
    this.selectedEquation,
    this.equationSlot = 0,
    this.equationCaret = 0,
    this.pictureCropMode = false,
    this.onChanged,
    this.onViewportChanged,
    this.onSelectVisual,
    this.onSelectFrame,
    this.onEditFrame,
    this.onSelectEquation,
    this.onBeginVisualTransform,
    this.onPreviewVisualMove,
    this.onPreviewVisualResize,
    this.onPreviewVisualCrop,
    this.onPreviewVisualRotate,
    this.onCommitVisualTransform,
    this.onBeginFrameTransform,
    this.onPreviewFrameMove,
    this.onPreviewFrameResize,
    this.onCommitFrameTransform,
    this.onActivateVisual,
    this.onExtendThroughVisual,
    this.isVisualInSelection,
    this.onJumpParagraph,
    this.onFollowLink,
    this.selectedCommentId,
    this.onSelectComment,
    this.onContextMenu,
    this.onReviewTap,
    this.onInsertTableRowAt,
    this.onInsertTableColumnAt,
    this.onBeginTableResize,
    this.onPreviewTableColumnWidth,
    this.onPreviewTableRowHeight,
    this.onCommitTableResize,
    this.selectedTable,
    this.onSelectTable,
    this.selectedTableBand,
    this.onSelectTableBand,
    this.storyParagraphs,
    this.bodyLayoutIsCurrent = false,
    this.editingHeader = false,
    this.editingFooter = false,
    this.onBeginHeaderFooterEdit,
    this.onEndHeaderFooterEdit,
    this.onBeginRulerEdit,
    this.onPreviewRulerEdit,
    this.onCommitRulerEdit,
    this.compact = false,
    this.wrapsToWindow = false,
    this.trimTrailingPageWhitespace = false,
    this.findHits = const <OfficeFindHit>[],
    this.zoteroFieldRanges = const <WordZoteroFieldSelectionRange>[],
    this.proofingFindings = const <WmlParagraph, List<OfficeProofingFinding>>{},
    this.proofingLookup,
    this.activeFindIndex = -1,
  });

  /// document API.
  final WmlDocument document;

  /// laidOut API.
  final LaidOutDocument laidOut;

  /// caret API.
  final CaretEngine caret;

  /// viewport API.
  final VirtualViewport? viewport;

  /// config API.
  final OfficeSurfaceConfig config;

  /// hasFocus API.
  final bool hasFocus;

  /// semanticsLabel API.
  final String semanticsLabel;

  /// semanticsValue API.
  final String semanticsValue;

  /// selectedVisual API.
  final WmlVisual? selectedVisual;

  /// selectedFrame API.
  final WmlFrame? selectedFrame;

  /// Hide move/resize knobs and edit the frame text.
  final bool editingFrame;

  /// selectedEquation API.
  final WmlEquation? selectedEquation;

  /// equationSlot API.
  final int equationSlot;

  /// equationCaret API.
  final int equationCaret;

  /// pictureCropMode API.
  final bool pictureCropMode;

  /// onBeginVisualTransform API.
  final VoidCallback? onBeginVisualTransform;

  /// Function API.
  final void Function(double dx, double dy)? onPreviewVisualMove;

  /// Function API.
  final void Function({required double width, required double height})?
  /// onPreviewVisualResize API.
  onPreviewVisualResize;

  /// Function API.
  final void Function({
    required double left,
    required double top,
    required double right,
    required double bottom,
  })?
  /// onPreviewVisualCrop API.
  onPreviewVisualCrop;

  /// onPreviewVisualRotate API.
  final ValueChanged<double>? onPreviewVisualRotate;

  /// onCommitVisualTransform API.
  final VoidCallback? onCommitVisualTransform;

  /// onBeginFrameTransform API.
  final VoidCallback? onBeginFrameTransform;

  /// Function API.
  final void Function(double dx, double dy)? onPreviewFrameMove;

  /// Function API.
  final void Function({required double width, required double height})?
  onPreviewFrameResize;

  /// onCommitFrameTransform API.
  final VoidCallback? onCommitFrameTransform;

  /// onChanged API.
  final VoidCallback? onChanged;

  /// Viewport page or zoom changes, independent of edits and selection.
  final VoidCallback? onViewportChanged;

  /// onSelectVisual API.
  final ValueChanged<OfficeVisual?>? onSelectVisual;

  /// onSelectFrame API.
  final ValueChanged<WmlFrame?>? onSelectFrame;

  /// Double-click enters text edit on a frame.
  final ValueChanged<WmlFrame>? onEditFrame;

  /// Function API.
  final void Function(WmlEquation? equation, int? slot, int? caret)?
  /// onSelectEquation API.
  onSelectEquation;

  /// onActivateVisual API.
  final ValueChanged<OfficeVisual>? onActivateVisual;

  /// onExtendThroughVisual API.
  final ValueChanged<OfficeVisual>? onExtendThroughVisual;

  /// Function API.
  final bool Function(OfficeVisual visual)? isVisualInSelection;

  /// onJumpParagraph API.
  final ValueChanged<int>? onJumpParagraph;

  /// onFollowLink API.
  final ValueChanged<WmlHyperlink>? onFollowLink;

  /// selectedCommentId API.
  final int? selectedCommentId;

  /// onSelectComment API.
  final ValueChanged<int?>? onSelectComment;

  /// onContextMenu API.
  final ValueChanged<OfficeContextHit>? onContextMenu;

  /// A completed primary tap on checked text or a tracked change.
  final ValueChanged<OfficeContextHit>? onReviewTap;

  /// Function API.
  final void Function(WmlTable table, int index)? onInsertTableRowAt;

  /// Function API.
  final void Function(WmlTable table, int index)? onInsertTableColumnAt;

  /// onBeginTableResize API.
  final ValueChanged<WmlTable>? onBeginTableResize;

  /// Function API.
  final void Function(WmlTable table, int col, double width)?
  /// onPreviewTableColumnWidth API.
  onPreviewTableColumnWidth;

  /// Function API.
  final void Function(WmlTable table, int row, double height)?
  /// onPreviewTableRowHeight API.
  onPreviewTableRowHeight;

  /// onCommitTableResize API.
  final ValueChanged<WmlTable>? onCommitTableResize;

  /// selectedTable API.
  final WmlTable? selectedTable;

  /// onSelectTable API.
  final ValueChanged<WmlTable?>? onSelectTable;
  final ({WmlTable table, bool column, int from, int to})? selectedTableBand;

  /// Function API.
  final void Function(
    WmlTable table, {
    required bool column,
    required int from,
    required int to,
  })?
  /// onSelectTableBand API.
  onSelectTableBand;

  /// storyParagraphs API.
  final List<WmlParagraph>? storyParagraphs;

  /// The body layout's source paragraphs are the live document paragraphs.
  final bool bodyLayoutIsCurrent;

  /// editingHeader API.
  final bool editingHeader;

  /// editingFooter API.
  final bool editingFooter;

  /// Function API.
  final void Function(int pageIndex, {required bool footer})?
  /// onBeginHeaderFooterEdit API.
  onBeginHeaderFooterEdit;

  /// onEndHeaderFooterEdit API.
  final VoidCallback? onEndHeaderFooterEdit;

  /// onBeginRulerEdit API.
  final VoidCallback? onBeginRulerEdit;

  /// onPreviewRulerEdit API.
  final ValueChanged<WordRulerEdit>? onPreviewRulerEdit;

  /// onCommitRulerEdit API.
  final VoidCallback? onCommitRulerEdit;

  /// compact API.
  final bool compact;

  /// Whether the pages are as wide as the window, not as the document says.
  /// Rulers and handles would then show and change the wrong measures.
  final bool wrapsToWindow;
  final bool trimTrailingPageWhitespace;

  /// findHits API.
  final List<OfficeFindHit> findHits;

  /// Temporary Zotero prompt context in original document coordinates.
  /// This overlay is independent of the writing selection, focus and Find.
  final List<WordZoteroFieldSelectionRange> zoteroFieldRanges;

  /// Current source-bound findings, indexed by exact paragraph identity.
  final Map<WmlParagraph, List<OfficeProofingFinding>> proofingFindings;

  /// When provided, resolves marks for individual paragraphs during paint.
  final List<OfficeProofingFinding>? Function(WmlParagraph)? proofingLookup;

  /// activeFindIndex API.
  final int activeFindIndex;

  @override
  /// createRenderObject API.
  RenderWordCanvas createRenderObject(BuildContext context) {
    return RenderWordCanvas(
      document: document,
      laidOut: laidOut,
      caret: caret,
      viewport: viewport ?? VirtualViewport(),
      config: config,
      hasFocus: hasFocus,
      semanticsLabel: semanticsLabel,
      semanticsValue: semanticsValue,
      selectedVisual: selectedVisual,
      selectedFrame: selectedFrame,
      editingFrame: editingFrame,
      selectedEquation: selectedEquation,
      equationSlot: equationSlot,
      equationCaret: equationCaret,
      pictureCropMode: pictureCropMode,
      onChanged: onChanged,
      onViewportChanged: onViewportChanged,
      onSelectVisual: onSelectVisual,
      onSelectFrame: onSelectFrame,
      onEditFrame: onEditFrame,
      onSelectEquation: onSelectEquation,
      onBeginVisualTransform: onBeginVisualTransform,
      onPreviewVisualMove: onPreviewVisualMove,
      onPreviewVisualResize: onPreviewVisualResize,
      onPreviewVisualCrop: onPreviewVisualCrop,
      onPreviewVisualRotate: onPreviewVisualRotate,
      onCommitVisualTransform: onCommitVisualTransform,
      onBeginFrameTransform: onBeginFrameTransform,
      onPreviewFrameMove: onPreviewFrameMove,
      onPreviewFrameResize: onPreviewFrameResize,
      onCommitFrameTransform: onCommitFrameTransform,
      onActivateVisual: onActivateVisual,
      onExtendThroughVisual: onExtendThroughVisual,
      isVisualInSelection: isVisualInSelection,
      onJumpParagraph: onJumpParagraph,
      onFollowLink: onFollowLink,
      selectedCommentId: selectedCommentId,
      onSelectComment: onSelectComment,
      onContextMenu: onContextMenu,
      onReviewTap: onReviewTap,
      onInsertTableRowAt: onInsertTableRowAt,
      onInsertTableColumnAt: onInsertTableColumnAt,
      onBeginTableResize: onBeginTableResize,
      onPreviewTableColumnWidth: onPreviewTableColumnWidth,
      onPreviewTableRowHeight: onPreviewTableRowHeight,
      onCommitTableResize: onCommitTableResize,
      selectedTable: selectedTable,
      onSelectTable: onSelectTable,
      selectedTableBand: selectedTableBand,
      onSelectTableBand: onSelectTableBand,
      storyParagraphs: storyParagraphs,
      bodyLayoutIsCurrent: bodyLayoutIsCurrent,
      editingHeader: editingHeader,
      editingFooter: editingFooter,
      onBeginHeaderFooterEdit: onBeginHeaderFooterEdit,
      onEndHeaderFooterEdit: onEndHeaderFooterEdit,
      onBeginRulerEdit: onBeginRulerEdit,
      onPreviewRulerEdit: onPreviewRulerEdit,
      onCommitRulerEdit: onCommitRulerEdit,
      compact: compact,
      wrapsToWindow: wrapsToWindow,
      trimTrailingPageWhitespace: trimTrailingPageWhitespace,
      findHits: findHits,
      zoteroFieldRanges: zoteroFieldRanges,
      proofingFindings: proofingFindings,
      proofingLookup: proofingLookup,
      activeFindIndex: activeFindIndex,
    );
  }

  @override
  /// updateRenderObject API.
  void updateRenderObject(BuildContext context, RenderWordCanvas renderObject) {
    final layoutChanged = !identical(renderObject.laidOut, laidOut);
    final documentChanged = !identical(renderObject.document, document);
    var needsLayout =
        layoutChanged ||
        renderObject.compact != compact ||
        renderObject.wrapsToWindow != wrapsToWindow ||
        renderObject.trimTrailingPageWhitespace != trimTrailingPageWhitespace;
    if (layoutChanged || documentChanged) {
      renderObject._selectionPaths.clear();
    }
    if (layoutChanged ||
        documentChanged ||
        !identical(renderObject.config, config) ||
        !identical(renderObject.config.theme, config.theme) ||
        renderObject.bodyLayoutIsCurrent != bodyLayoutIsCurrent ||
        renderObject.selectedCommentId != selectedCommentId) {
      renderObject._clearTextPictures();
    }
    renderObject
      ..document = document
      ..laidOut = laidOut
      ..caret = caret
      ..config = config
      ..hasFocus = hasFocus
      ..semanticsLabel = semanticsLabel
      ..semanticsValue = semanticsValue
      ..selectedVisual = selectedVisual
      ..selectedFrame = selectedFrame
      ..editingFrame = editingFrame
      ..selectedEquation = selectedEquation
      ..equationSlot = equationSlot
      ..equationCaret = equationCaret
      ..pictureCropMode = pictureCropMode
      ..onChanged = onChanged
      ..onViewportChanged = onViewportChanged
      ..onSelectVisual = onSelectVisual
      ..onSelectFrame = onSelectFrame
      ..onEditFrame = onEditFrame
      ..onSelectEquation = onSelectEquation
      ..onBeginVisualTransform = onBeginVisualTransform
      ..onPreviewVisualMove = onPreviewVisualMove
      ..onPreviewVisualResize = onPreviewVisualResize
      ..onPreviewVisualCrop = onPreviewVisualCrop
      ..onPreviewVisualRotate = onPreviewVisualRotate
      ..onCommitVisualTransform = onCommitVisualTransform
      ..onBeginFrameTransform = onBeginFrameTransform
      ..onPreviewFrameMove = onPreviewFrameMove
      ..onPreviewFrameResize = onPreviewFrameResize
      ..onCommitFrameTransform = onCommitFrameTransform
      ..onActivateVisual = onActivateVisual
      ..onExtendThroughVisual = onExtendThroughVisual
      ..isVisualInSelection = isVisualInSelection
      ..onJumpParagraph = onJumpParagraph
      ..onFollowLink = onFollowLink
      ..selectedCommentId = selectedCommentId
      ..onSelectComment = onSelectComment
      ..onContextMenu = onContextMenu
      ..onReviewTap = onReviewTap
      ..onInsertTableRowAt = onInsertTableRowAt
      ..onInsertTableColumnAt = onInsertTableColumnAt
      ..onBeginTableResize = onBeginTableResize
      ..onPreviewTableColumnWidth = onPreviewTableColumnWidth
      ..onPreviewTableRowHeight = onPreviewTableRowHeight
      ..onCommitTableResize = onCommitTableResize
      ..selectedTable = selectedTable
      ..onSelectTable = onSelectTable
      ..selectedTableBand = selectedTableBand
      ..onSelectTableBand = onSelectTableBand
      ..storyParagraphs = storyParagraphs
      ..bodyLayoutIsCurrent = bodyLayoutIsCurrent
      ..editingHeader = editingHeader
      ..editingFooter = editingFooter
      ..onBeginHeaderFooterEdit = onBeginHeaderFooterEdit
      ..onEndHeaderFooterEdit = onEndHeaderFooterEdit
      ..onBeginRulerEdit = onBeginRulerEdit
      ..onPreviewRulerEdit = onPreviewRulerEdit
      ..onCommitRulerEdit = onCommitRulerEdit
      ..compact = compact
      ..wrapsToWindow = wrapsToWindow
      ..trimTrailingPageWhitespace = trimTrailingPageWhitespace
      ..findHits = findHits
      ..zoteroFieldRanges = zoteroFieldRanges
      ..proofingFindings = proofingFindings
      ..proofingLookup = proofingLookup
      ..activeFindIndex = activeFindIndex;
    if (viewport != null && !identical(renderObject.viewport, viewport)) {
      renderObject._scrollMotion.stop();
      renderObject.viewport = viewport!;
      // A replacement viewport has no extent until layout initializes it.
      // Painting with a zero extent culls every page after the first one.
      needsLayout = true;
    }
    if (needsLayout) {
      // Content size and viewport bounds may change even when the host keeps
      // the same widget constraints and reuses this render object.
      renderObject.markNeedsLayout();
    }
    renderObject.markNeedsPaint();
  }
}

/// Class RenderWordCanvas.
typedef _TextPaintKey = ({
  bool overlay,
  String text,
  String? family,
  double fontSize,
  bool bold,
  bool italic,
  bool kerning,
  int bidiLevel,
  WmlUnderline underline,
  Color ink,
  String? themeFamily,
});

// Snapshots only values that can change recorded body ink without a new layout.
// Adaptive-color inputs stay absent when authored document colors are used.
typedef _PageTextInkState = ({
  int? selectedCommentId,
  ({
    WmlTable? selectedTable,
    ({WmlTable table, bool column, int from, int to})? selectedTableBand,
    ({int from, int to})? spanningSelection,
    WordTableCellRange? rectangularSelection,
    Color selectionFill,
    bool editingHeader,
    bool editingFooter,
    bool pageUsesActiveStory,
  })?
  adaptive,
});

class _CachedPageText {
  _CachedPageText(this.inkState, this.body, {required this.wasCentered});

  final _PageTextInkState inkState;
  final ui.Picture body;
  bool wasCentered;
  ui.Picture? notes;

  int get approximateBytesUsed =>
      body.approximateBytesUsed + (notes?.approximateBytesUsed ?? 0);

  void dispose() {
    body.dispose();
    notes?.dispose();
  }
}

class RenderWordCanvas extends RenderBox
    with RelayoutWhenSystemFontsChangeMixin
    implements MouseTrackerAnnotation {
  /// RenderWordCanvas API.
  RenderWordCanvas({
    required this.document,
    required this.laidOut,
    required this.caret,
    required this.viewport,
    required this.config,
    required this.hasFocus,
    required this.semanticsLabel,
    required this.semanticsValue,
    this.selectedVisual,
    this.selectedFrame,
    this.editingFrame = false,
    this.selectedEquation,
    this.equationSlot = 0,
    this.equationCaret = 0,
    this.pictureCropMode = false,
    this.onChanged,
    this.onViewportChanged,
    this.onSelectVisual,
    this.onSelectFrame,
    this.onEditFrame,
    this.onSelectEquation,
    this.onBeginVisualTransform,
    this.onPreviewVisualMove,
    this.onPreviewVisualResize,
    this.onPreviewVisualCrop,
    this.onPreviewVisualRotate,
    this.onCommitVisualTransform,
    this.onBeginFrameTransform,
    this.onPreviewFrameMove,
    this.onPreviewFrameResize,
    this.onCommitFrameTransform,
    this.onActivateVisual,
    this.onExtendThroughVisual,
    this.isVisualInSelection,
    this.onJumpParagraph,
    this.onFollowLink,
    this.selectedCommentId,
    this.onSelectComment,
    this.onContextMenu,
    this.onReviewTap,
    this.onInsertTableRowAt,
    this.onInsertTableColumnAt,
    this.onBeginTableResize,
    this.onPreviewTableColumnWidth,
    this.onPreviewTableRowHeight,
    this.onCommitTableResize,
    this.selectedTable,
    this.onSelectTable,
    this.selectedTableBand,
    this.onSelectTableBand,
    this.storyParagraphs,
    this.bodyLayoutIsCurrent = false,
    this.editingHeader = false,
    this.editingFooter = false,
    this.onBeginHeaderFooterEdit,
    this.onEndHeaderFooterEdit,
    this.onBeginRulerEdit,
    this.onPreviewRulerEdit,
    this.onCommitRulerEdit,
    this.compact = false,
    this.wrapsToWindow = false,
    this.trimTrailingPageWhitespace = false,
    this.findHits = const <OfficeFindHit>[],
    this.zoteroFieldRanges = const <WordZoteroFieldSelectionRange>[],
    this.proofingFindings = const <WmlParagraph, List<OfficeProofingFinding>>{},
    this.proofingLookup,
    this.activeFindIndex = -1,
  });

  /// document API.
  WmlDocument document;

  /// laidOut API.
  LaidOutDocument laidOut;

  /// caret API.
  CaretEngine caret;

  /// viewport API.
  VirtualViewport viewport;

  /// config API.
  OfficeSurfaceConfig config;

  /// hasFocus API.
  bool hasFocus;

  /// semanticsLabel API.
  String semanticsLabel;

  /// semanticsValue API.
  String semanticsValue;

  /// selectedVisual API.
  WmlVisual? selectedVisual;

  /// selectedFrame API.
  WmlFrame? selectedFrame;

  /// Hide move/resize knobs and edit the frame text.
  bool editingFrame;

  /// selectedEquation API.
  WmlEquation? selectedEquation;

  /// equationSlot API.
  int equationSlot;

  /// equationCaret API.
  int equationCaret;

  /// pictureCropMode API.
  bool pictureCropMode;

  /// onBeginVisualTransform API.
  VoidCallback? onBeginVisualTransform;

  /// Function API.
  void Function(double dx, double dy)? onPreviewVisualMove;

  /// Function API.
  void Function({required double width, required double height})?
  /// onPreviewVisualResize API.
  onPreviewVisualResize;

  /// Function API.
  void Function({
    required double left,
    required double top,
    required double right,
    required double bottom,
  })?
  /// onPreviewVisualCrop API.
  onPreviewVisualCrop;

  /// onPreviewVisualRotate API.
  ValueChanged<double>? onPreviewVisualRotate;

  /// onCommitVisualTransform API.
  VoidCallback? onCommitVisualTransform;

  /// onBeginFrameTransform API.
  VoidCallback? onBeginFrameTransform;

  /// Function API.
  void Function(double dx, double dy)? onPreviewFrameMove;

  /// Function API.
  void Function({required double width, required double height})?
  onPreviewFrameResize;

  /// onCommitFrameTransform API.
  VoidCallback? onCommitFrameTransform;

  /// onChanged API.
  VoidCallback? onChanged;

  /// Viewport page or zoom changes, independent of edits and selection.
  VoidCallback? onViewportChanged;

  /// onSelectVisual API.
  ValueChanged<OfficeVisual?>? onSelectVisual;

  /// onSelectFrame API.
  ValueChanged<WmlFrame?>? onSelectFrame;

  /// Double-click enters text edit on a frame.
  ValueChanged<WmlFrame>? onEditFrame;

  /// Function API.
  void Function(WmlEquation? equation, int? slot, int? caret)? onSelectEquation;

  /// onActivateVisual API.
  ValueChanged<OfficeVisual>? onActivateVisual;

  /// onExtendThroughVisual API.
  ValueChanged<OfficeVisual>? onExtendThroughVisual;

  /// Function API.
  bool Function(OfficeVisual visual)? isVisualInSelection;

  /// onJumpParagraph API.
  ValueChanged<int>? onJumpParagraph;

  /// onFollowLink API.
  ValueChanged<WmlHyperlink>? onFollowLink;

  /// selectedCommentId API.
  int? selectedCommentId;

  /// onSelectComment API.
  ValueChanged<int?>? onSelectComment;

  /// onContextMenu API.
  ValueChanged<OfficeContextHit>? onContextMenu;

  /// A completed primary tap on checked text or a tracked change.
  ValueChanged<OfficeContextHit>? onReviewTap;

  /// Function API.
  void Function(WmlTable table, int index)? onInsertTableRowAt;

  /// Function API.
  void Function(WmlTable table, int index)? onInsertTableColumnAt;

  /// onBeginTableResize API.
  ValueChanged<WmlTable>? onBeginTableResize;

  /// Function API.
  void Function(WmlTable table, int col, double width)?
  /// onPreviewTableColumnWidth API.
  onPreviewTableColumnWidth;

  /// Function API.
  void Function(WmlTable table, int row, double height)?
  /// onPreviewTableRowHeight API.
  onPreviewTableRowHeight;

  /// onCommitTableResize API.
  ValueChanged<WmlTable>? onCommitTableResize;

  /// selectedTable API.
  WmlTable? selectedTable;

  /// onSelectTable API.
  ValueChanged<WmlTable?>? onSelectTable;

  /// selectedTableBand API.
  ({WmlTable table, bool column, int from, int to})? selectedTableBand;

  /// Function API.
  void Function(
    WmlTable table, {
    required bool column,
    required int from,
    required int to,
  })?
  /// onSelectTableBand API.
  onSelectTableBand;

  /// storyParagraphs API.
  List<WmlParagraph>? storyParagraphs;

  /// Whether the layout's body source paragraphs are authoritative.
  bool bodyLayoutIsCurrent;

  /// editingHeader API.
  bool editingHeader;

  /// editingFooter API.
  bool editingFooter;

  /// Function API.
  void Function(int pageIndex, {required bool footer})? onBeginHeaderFooterEdit;

  /// onEndHeaderFooterEdit API.
  VoidCallback? onEndHeaderFooterEdit;

  /// onBeginRulerEdit API.
  VoidCallback? onBeginRulerEdit;

  /// onPreviewRulerEdit API.
  ValueChanged<WordRulerEdit>? onPreviewRulerEdit;

  /// onCommitRulerEdit API.
  VoidCallback? onCommitRulerEdit;

  /// compact API.
  bool compact;

  /// See [WordCanvas.wrapsToWindow].
  bool wrapsToWindow;
  bool trimTrailingPageWhitespace;
  double? _lastPageContentBottom;

  /// findHits API.
  List<OfficeFindHit> findHits;

  /// Source-bound Zotero prompt context; never a replacement caret selection.
  List<WordZoteroFieldSelectionRange> zoteroFieldRanges;

  Map<WmlParagraph, List<OfficeProofingFinding>> proofingFindings;
  List<OfficeProofingFinding>? Function(WmlParagraph)? proofingLookup;

  List<OfficeProofingFinding>? _proofingFor(WmlParagraph? paragraph) {
    if (paragraph == null) return null;
    final lookup = proofingLookup;
    return lookup == null ? proofingFindings[paragraph] : lookup(paragraph);
  }

  /// activeFindIndex API.
  int activeFindIndex;

  /// editingFooter API.
  bool get _editingHeaderFooter => editingHeader || editingFooter;

  bool _isActiveHeaderFooterLine(LaidOutLine line) =>
      _editingHeaderFooter &&
      storyParagraphs?.contains(line.sourceParagraph) == true &&
      (editingFooter ? line.isFooter : !line.isFooter);

  bool _pageUsesHeaderFooterStory(LaidOutPage page) =>
      (editingFooter ? page.footer : page.header).any(
        _isActiveHeaderFooterLine,
      );

  bool _caretIsOnLine(LaidOutLine line, {required bool lastOfParagraph}) {
    if (line.paragraphIndex != caret.paragraphIndex) return false;
    final offsets = line.proofingOffsets;
    if (line.glyphs.isNotEmpty || offsets == null) {
      return caret.isOnLine(line, lastOfParagraph: lastOfParagraph);
    }
    final sourceOffsets = offsets.whereType<int>().toList(growable: false);
    if (sourceOffsets.isEmpty) return false;
    if (sourceOffsets.contains(caret.logicalIndex)) return true;
    final source = line.sourceParagraph?.text ?? line.sourceText ?? '';
    // Trimmed whitespace stays in the source. Its caret sits at the nearest
    // painted edge; tab-separated parts keep their own source boundaries.
    final first = sourceOffsets.first;
    final last = sourceOffsets.last;
    return (caret.logicalIndex < first &&
            first <= source.length &&
            source.substring(0, first).trim().isEmpty) ||
        (caret.logicalIndex > last &&
            last <= source.length &&
            source.substring(last).trim().isEmpty);
  }

  TapGestureRecognizer? _tap;
  PanGestureRecognizer? _pan;
  DateTime? _lastTapAt;
  Offset? _lastTapPos;
  var _tapCount = 0;

  /// VisualImageCache API.
  final VisualImageCache _images = VisualImageCache(
    decodedByteBudget: 64 * 1024 * 1024,
  );

  // Keep recently reused painters separate from first-use runs. A cold page
  // can contain hundreds of unique runs without evicting the commonly styled
  // words that other pages need. The total native painter budget stays fixed.
  static const _maxTextPainters = 512;
  static const _maxReusedTextPainters = 384;
  final _newTextPainters = <_TextPaintKey, TextPainter>{};
  final _reusedTextPainters = <_TextPaintKey, TextPainter>{};
  var _overlayPainterBuildCount = 0;

  @visibleForTesting
  int get debugOverlayPainterBuildCount => _overlayPainterBuildCount;
  final _proofingLines = <LaidOutLine, _LineProofingGeometry>{};
  static const _maxProofingLines = 512;
  final Map<(int, int, int, int), Path> _proofingPaths =
      <(int, int, int, int), Path>{};
  // Null records a page whose selection has no text band, such as when
  // the selection is off-page or painted entirely as whole table cells.
  final _selectionPaths =
      <(LaidOutPage, int, int, int, int, WmlTable?), Path?>{};
  (int, int, int, int)? _cellSelectionKey;
  ({WordTableCellRange range, Set<WmlTableCell> owners})? _cachedCellSelection;
  final _textPictures = <LaidOutPage, _CachedPageText>{};
  static const int _maxTextPicturePages = 8;
  static const int _maxTextPictureBytes = 24 * 1024 * 1024;
  var _textPictureBytes = 0;

  @visibleForTesting
  int get debugCachedTextPageCount => _textPictures.length;

  @visibleForTesting
  Set<int> get debugCachedTextPageIndices =>
      _textPictures.keys.map((page) => page.index).toSet();

  @visibleForTesting
  int get debugCachedNoteTextPageCount =>
      _textPictures.values.where((entry) => entry.notes != null).length;

  WmlDocument? _paragraphIndicesFor;
  Map<WmlParagraph, int>? _paragraphIndicesCache;
  List<WmlParagraph>? _bodyParagraphsSnapshot;
  Map<int, List<WmlRevision>>? _bodyRevisionPaintIndex;
  Map<WmlParagraph, List<WordZoteroFieldSelectionRange>>? _zoteroPaintIndex;
  final Map<LaidOutPage, Map<int, WmlFrame>> _frameOwnersCache =
      <LaidOutPage, Map<int, WmlFrame>>{};
  final _pageCellIndices = <LaidOutPage, WordPageCellIndex>{};
  final _pageTextHitIndices = <LaidOutPage, WordPageTextHitIndex>{};
  final _bodyCaretLines = <(LaidOutPage, int), List<LaidOutLine>>{};
  final _pageParagraphRanges = <LaidOutPage, ({int first, int last})?>{};
  final _tableGeometry = <LaidOutPage, List<_TableGeom>>{};

  final _pageProofingPictures = <LaidOutPage, ui.Picture>{};
  final _pageDecorationPictures = <LaidOutPage, ui.Picture>{};
  final _pageBackdrops = <(Size, Color, Color), ui.Picture>{};
  final _rulerTicks = WordRulerTickCache();
  late final _scrollMotion = ViewportScrollMotion(
    _panViewport,
    () => viewport.origin,
  );
  final _formattingMarkPainters = <(String, Color, String?), TextPainter>{};
  TextPainter? _scrollTipPainter;
  String? _scrollTipLabel;
  (int, int)? _findHitParagraphRange;
  Map<int, List<(int, OfficeFindHit)>>? _findHitsByParagraph;

  /// Caret visibility changes do not invalidate page content.
  void repaintCaret() => super.markNeedsPaint();

  @override
  void markNeedsPaint() {
    _bodyParagraphsSnapshot = null;
    _bodyRevisionPaintIndex = null;
    _zoteroPaintIndex = null;
    _findHitsByParagraph = null;
    // A model or proofing update may mutate findings behind the lookup.
    for (final picture in _pageProofingPictures.values) {
      picture.dispose();
    }
    _pageProofingPictures.clear();
    _clearPageDecorations();
    super.markNeedsPaint();
  }

  void _clearPageDecorations() {
    for (final picture in _pageDecorationPictures.values) {
      picture.dispose();
    }
    _pageDecorationPictures.clear();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  void dispose() {
    _scrollMotion.dispose();
    _selectionScrollTicker?.dispose();
    _rulerTicks.clear();
    _images.dispose();
    for (final picture in _pageProofingPictures.values) {
      picture.dispose();
    }
    for (final picture in _pageBackdrops.values) {
      picture.dispose();
    }
    _clearPageDecorations();
    _scrollTipPainter?.dispose();
    _clearTextPainters();
    _proofingPaths.clear();
    _selectionPaths.clear();
    _clearTextPictures();
    super.dispose();
  }

  @override
  void systemFontsDidChange() {
    _rulerTicks.clear();
    _scrollTipPainter?.dispose();
    _scrollTipPainter = null;
    markNeedsPaint();
    _selectionPaths.clear();
    _clearTextPainters();
    _clearTextPictures();
    super.systemFontsDidChange();
  }

  void _clearTextPainters() {
    for (final painter in _newTextPainters.values) {
      painter.dispose();
    }
    for (final painter in _reusedTextPainters.values) {
      painter.dispose();
    }
    _newTextPainters.clear();
    _reusedTextPainters.clear();
    for (final painter in _formattingMarkPainters.values) {
      painter.dispose();
    }
    _formattingMarkPainters.clear();
  }

  void _clearTextPictures() {
    _bodyParagraphsSnapshot = null;
    _cellSelectionKey = null;
    _cachedCellSelection = null;
    _bodyRevisionPaintIndex = null;
    _zoteroPaintIndex = null;
    for (final cached in _textPictures.values) {
      cached.dispose();
    }
    _textPictures.clear();
    _proofingLines.clear();
    _textPictureBytes = 0;
    _paragraphIndicesFor = null;
    _paragraphIndicesCache = null;
    _frameOwnersCache.clear();
    _pageCellIndices.clear();
    _pageTextHitIndices.clear();
    _pageParagraphRanges.clear();
    _bodyCaretLines.clear();
    _tableGeometry.clear();
  }

  LaidOutDocument? _fittedLayout;
  final Set<LaidOutPage> _fittedPages = <LaidOutPage>{};
  int? _visualHandle;
  var _draggingVisual = false;
  int? _frameHandle;
  var _draggingFrame = false;
  ({WmlTable table, bool column, int index, double start})? _tableResize;
  ({WmlTable table, bool column, int anchor, int current})? _tableBand;
  Offset? _hoverLocal;
  Ticker? _selectionScrollTicker;
  Offset? _selectionDragPointer;
  Duration _selectionScrollElapsed = Duration.zero;
  var _scrollDrag = false;
  int? _scrollPageTip;
  var _panZoomScale = 1.0;
  RulerHit? _rulerHover;
  RulerHit? _rulerDrag;
  Offset? _rulerDown;
  ({double pointerX, double pageX})? _indentDragPosition;
  WmlIndent? _rulerIndent;
  List<WmlTabStop>? _rulerTabs;
  WmlPageMargins? _rulerMargins;
  String? _rulerReadout;
  var _rulerCreatedTab = false;

  static const double _pointsToPixels = 96 / 72;
  static const double _scrollBar = 14;

  /// theme API.
  OfficeTheme get _theme => config.theme;

  double _snapRuler(double points, {required bool disable}) =>
      WordRuler.snap(points, disable: disable, unit: config.lengthUnit);

  String _rulerLabel(double points) =>
      WordRuler.measurementLabel(points, unit: config.lengthUnit);

  double get _viewScale => viewport.scale * _pointsToPixels;

  @override
  /// cursor API.
  MouseCursor get cursor => cursorFor(_hoverLocal);

  @override
  /// onEnter API.
  PointerEnterEventListener? get onEnter => null;

  @override
  /// onExit API.
  PointerExitEventListener? get onExit => (_) {
    _hoverLocal = null;
  };

  @override
  /// validForMouseTracker API.
  bool get validForMouseTracker => attached;

  @override
  /// hitTestSelf API.
  bool hitTestSelf(Offset position) {
    _hoverLocal = position;
    return true;
  }

  /// cursorFor API.
  MouseCursor cursorFor(Offset? window) {
    if (window == null || !config.allowsSelection) {
      return SystemMouseCursors.basic;
    }
    if (_rulerDrag != null || _inRuler(window)) {
      return WordRuler.cursorFor(_rulerDrag ?? _rulerHit(window));
    }
    if (_draggingVisual) {
      return _cursorForHandle(_visualHandle ?? 9);
    }
    if (_draggingFrame) {
      return _cursorForHandle(_frameHandle ?? 9);
    }
    if (_tableResize != null) {
      return _tableResize!.column
          ? SystemMouseCursors.resizeColumn
          : SystemMouseCursors.resizeRow;
    }
    if (_tableBand != null) {
      return _tableBand!.column
          ? SystemMouseCursors.resizeDown
          : SystemMouseCursors.resizeRight;
    }
    final (int page, Offset local) = _hitPage(window);
    if (page < 0 || page >= laidOut.pages.length) {
      return SystemMouseCursors.basic;
    }
    final LaidOutPage laidPage = laidOut.pages[page];
    final LaidOutBox? selectedBox = _selectedVisualBoxOn(page);
    if (selectedBox != null && _arrangesObjects) {
      final int? handle = TransformHandles(
        Rect.fromLTWH(
          selectedBox.x,
          selectedBox.y,
          selectedBox.width,
          selectedBox.height,
        ),
      ).hit(local, radius: 12, showRotate: !pictureCropMode);
      if (handle != null) {
        return _cursorForHandle(handle);
      }
      if (_boxContains(selectedBox, local, pad: 2)) {
        return SystemMouseCursors.move;
      }
    }
    final LaidOutBox? selectedFrameBox = _selectedFrameBoxOn(page);
    if (selectedFrameBox != null && _arrangesObjects) {
      if (editingFrame) {
        if (_boxContains(selectedFrameBox, local, pad: 2)) {
          return SystemMouseCursors.text;
        }
      } else {
        final int? handle = TransformHandles(
          Rect.fromLTWH(
            selectedFrameBox.x,
            selectedFrameBox.y,
            selectedFrameBox.width,
            selectedFrameBox.height,
          ),
        ).hit(local, radius: 12, showRotate: false);
        if (handle != null) {
          return _cursorForHandle(handle);
        }
        if (_boxContains(selectedFrameBox, local, pad: 2)) {
          return SystemMouseCursors.move;
        }
      }
    }
    final WmlHyperlink? link = _linkAt(laidPage, local);
    if (link != null) {
      return _ctrlFollow ? SystemMouseCursors.click : SystemMouseCursors.text;
    }
    if (_equationAt(laidPage, local) != null) {
      return SystemMouseCursors.text;
    }
    final LaidOutBox? visualBox = _visualAt(laidPage, local);
    if (visualBox != null) {
      return config.allowsMutation
          ? SystemMouseCursors.grab
          : SystemMouseCursors.click;
    }
    if (_frameAt(laidPage, local) != null) {
      return config.allowsMutation
          ? SystemMouseCursors.grab
          : SystemMouseCursors.click;
    }
    if (_tableHandleAt(laidPage, local) != null ||
        _insertHoverAt(laidPage, local) != null) {
      return SystemMouseCursors.click;
    }
    final MouseCursor? table = _tableEdgeCursor(laidPage, local);
    if (table != null) {
      return table;
    }
    final _TableBandHit? band = _tableBandAt(laidPage, local);
    if (band != null) {
      return band.column
          ? SystemMouseCursors.resizeDown
          : SystemMouseCursors.resizeRight;
    }
    if (local.dx >= 0 &&
        local.dx <= laidPage.width &&
        local.dy >= 0 &&
        local.dy <= laidPage.height) {
      return SystemMouseCursors.text;
    }
    return SystemMouseCursors.basic;
  }

  static MouseCursor _cursorForHandle(int handle) {
    return switch (handle) {
      0 || 4 => SystemMouseCursors.resizeUpLeftDownRight,
      2 || 6 => SystemMouseCursors.resizeUpRightDownLeft,
      1 || 5 => SystemMouseCursors.resizeUpDown,
      3 || 7 => SystemMouseCursors.resizeLeftRight,
      8 => SystemMouseCursors.grab,
      9 => SystemMouseCursors.move,
      _ => SystemMouseCursors.basic,
    };
  }

  /// pad API.
  static bool _boxContains(LaidOutBox box, Offset local, {double pad = 0}) {
    return local.dx >= box.x - pad &&
        local.dx <= box.x + box.width + pad &&
        local.dy >= box.y - pad &&
        local.dy <= box.y + box.height + pad;
  }

  LaidOutBox? _selectedVisualBoxOn(int page) {
    final WmlVisual? selected = selectedVisual;
    if (selected == null || page < 0 || page >= laidOut.pages.length) {
      return null;
    }
    for (final LaidOutBox box in laidOut.pages[page].frames) {
      if (box.visual != null && identical(box.visual, selected.visual)) {
        return box;
      }
    }
    return null;
  }

  MouseCursor? _tableEdgeCursor(LaidOutPage page, Offset local) {
    final ({WmlTable table, bool column, int index, double start})? edge =
        _tableEdgeAt(page, local);
    if (edge == null) {
      return null;
    }
    return edge.column
        ? SystemMouseCursors.resizeColumn
        : SystemMouseCursors.resizeRow;
  }

  ({WmlTable table, bool column, int index, double start})? _tableEdgeAt(
    LaidOutPage page,
    Offset local,
  ) {
    if (!_arrangesObjects) {
      return null;
    }
    const double slop = 5;
    for (final _TableGeom table in _tablesOn(page)) {
      if (!table.bounds.inflate(slop).contains(local)) {
        continue;
      }
      for (int i = 1; i <= table.colCount; i++) {
        final double x = table.colBoundary(i);
        final distance = (local.dx - x).abs();
        if (distance <= slop) {
          // Fitted text can reach the resize margin in a normally padded cell.
          // Keep the border itself draggable and let clicks on the text edit it.
          if (distance > 2 && _fittedTextAt(page, local)) continue;
          final int col = i - 1;
          final double width =
              col < table.table.grid.length &&
                  table.table.properties.preferredWidthPercent == null
              ? table.table.grid[col]
              : (table.colBoundary(i) - table.colBoundary(col)).abs().clamp(
                  24,
                  900,
                );
          return (table: table.table, column: true, index: col, start: width);
        }
      }
      for (int i = 1; i <= table.rowCount; i++) {
        final double y = table.rowBoundary(i);
        if ((local.dy - y).abs() <= slop) {
          final int row = i - 1;
          final double height = row < table.table.rows.length
              ? (table.table.rows[row].height ??
                    (table.rowBoundary(i) - table.rowBoundary(row)))
              : 24;
          return (table: table.table, column: false, index: row, start: height);
        }
      }
    }
    return null;
  }

  bool _fittedTextAt(LaidOutPage page, Offset local) {
    final line = _lineAt(page, local);
    return line != null &&
        line.horizontalScale != 1 &&
        local.dy >= line.y &&
        local.dy <= line.y + line.height &&
        local.dx >= line.x &&
        local.dx <= line.x + line.width;
  }

  bool _tryTableResize(Offset window) {
    final (int page, Offset local) = _hitPage(window);
    if (page < 0 || page >= laidOut.pages.length) {
      return false;
    }
    final ({WmlTable table, bool column, int index, double start})? edge =
        _tableEdgeAt(laidOut.pages[page], local);
    if (edge == null) {
      return false;
    }
    _tableResize = edge;
    onBeginTableResize?.call(edge.table);
    markNeedsPaint();
    onChanged?.call();
    return true;
  }

  void _dragTableEdge(Offset delta) {
    final ({WmlTable table, bool column, int index, double start})? drag =
        _tableResize;
    if (drag == null) {
      return;
    }
    final Offset page = Offset(delta.dx / _viewScale, delta.dy / _viewScale);
    if (drag.column) {
      final double next = (drag.start + page.dx).clamp(24, 900);
      _tableResize = (
        table: drag.table,
        column: true,
        index: drag.index,
        start: next,
      );
      onPreviewTableColumnWidth?.call(drag.table, drag.index, next);
    } else {
      final double next = (drag.start + page.dy).clamp(16, 480);
      _tableResize = (
        table: drag.table,
        column: false,
        index: drag.index,
        start: next,
      );
      onPreviewTableRowHeight?.call(drag.table, drag.index, next);
    }
  }

  @override
  /// performLayout API.
  void performLayout() {
    _lastPageContentBottom = null;
    if (trimTrailingPageWhitespace && laidOut.pages.isNotEmpty) {
      final lastPage = laidOut.pages.last;
      if (lastPage.header.isEmpty &&
          lastPage.footer.isEmpty &&
          lastPage.notes.isEmpty &&
          lastPage.frames.isEmpty) {
        _lastPageContentBottom =
            lastPage.lines.fold<double>(
              24,
              (bottom, line) => math.max(bottom, line.y + line.height),
            ) +
            18;
      }
    }
    final double scale = compact ? 1 : _viewScale;
    final Size content;
    if (compact) {
      var bottom = 24.0;
      if (laidOut.pages.isNotEmpty) {
        for (final LaidOutLine line in laidOut.pages.first.lines) {
          final double edge = line.y + line.height;
          if (edge > bottom) {
            bottom = edge;
          }
        }
      }
      content = Size(
        constraints.hasBoundedWidth
            ? constraints.maxWidth
            : laidOut.pageSize.width,
        bottom + 8,
      );
    } else {
      content = Size(
        laidOut.maxPageWidth * scale + 64,
        laidOut.pageStackTop(math.max(1, laidOut.pages.length), scale),
      );
    }
    size = compact
        ? constraints.constrain(content)
        : (constraints.hasBoundedWidth && constraints.hasBoundedHeight
              ? constraints.constrain(constraints.biggest)
              : constraints.constrain(content));
    viewport.extent = size;
    if (!compact) {
      _fitViewport();
      _clampViewport();
    }
    _resetPaintFit();
  }

  double get _pageSideGutter => VirtualViewport.pageGutter(size.width);

  void _fitViewport() {
    final next = viewport.fitScale(
      pageWidth: _maxPageWidthPt * _pointsToPixels,
      available: size.width - _scrollBar,
    );
    if (next == null || (next - viewport.scale).abs() < 0.0001) return;
    final fit = viewport.fit;
    _zoomViewport(next / viewport.scale);
    viewport.fit = fit;
    // The host shows the zoom, but cannot build during layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) _notifyViewportChanged();
    });
  }

  /// A view as narrow as a phone's has no room for them.
  bool get _showRulers =>
      !wrapsToWindow &&
      config.effectiveShowRulers(Size(size.width, double.infinity));

  /// Whether objects can be moved and resized with the pointer.
  bool get _arrangesObjects => config.allowsMutation && !wrapsToWindow;

  double get _maxPageWidthPt => laidOut.maxPageWidth;

  Size get _contentSize {
    final double scale = _viewScale;
    final fullHeight = laidOut.pageStackTop(
      math.max(1, laidOut.pages.length),
      scale,
    );
    final lastPageBottom = _lastPageContentBottom;
    final stackH = lastPageBottom == null
        ? fullHeight
        : math.min(
            fullHeight,
            laidOut.pageStackTop(laidOut.pages.length - 1, scale) +
                lastPageBottom * scale,
          );
    return Size(
      _maxPageWidthPt * scale + _pageSideGutter * 2 + _scrollBar,
      stackH,
    );
  }

  void _clampViewport() {
    viewport.clampTo(content: _contentSize, view: size);
  }

  double get _rulerInset => _showRulers ? OfficeChrome.rulerSize : 0;

  Rect get _vTrack {
    final double top = _rulerInset;
    return Rect.fromLTWH(
      size.width - _scrollBar,
      top,
      _scrollBar,
      math.max(0, size.height - top),
    );
  }

  /// max API.
  double get _maxScrollY => math.max(0, _contentSize.height - size.height);

  Rect get _vThumb {
    final double maxY = _maxScrollY;
    final double trackH = _vTrack.height;
    final double thumbH =
        (_contentSize.height <= 0
                ? 22.0
                : trackH * (size.height / _contentSize.height))
            // A very low window has no room for the usual least size.
            .clamp(math.min(22.0, trackH), trackH);
    final double y = maxY <= 0
        ? _vTrack.top
        : _vTrack.top + (trackH - thumbH) * (viewport.origin.dy / maxY);
    return Rect.fromLTWH(_vTrack.left + 2, y, _vTrack.width - 4, thumbH);
  }

  int _pageAtViewport() {
    return laidOut.pageIndexAtContentY(
      viewport.origin.dy + size.height * 0.35,
      _viewScale,
    );
  }

  void _jumpScroll(Offset local) {
    final double maxY = _maxScrollY;
    if (maxY <= 0 || _vTrack.height <= 0) {
      return;
    }
    final double t = ((local.dy - _vTrack.top) / _vTrack.height).clamp(0, 1);
    viewport.origin = Offset(viewport.origin.dx, maxY * t);
    _clampViewport();
    _scrollPageTip = _pageAtViewport();
  }

  void _dragScroll(Offset delta) {
    final double maxY = _maxScrollY;
    if (maxY <= 0 || _vTrack.height <= 0) {
      return;
    }
    viewport.origin = Offset(
      viewport.origin.dx,
      viewport.origin.dy + delta.dy * (maxY / _vTrack.height),
    );
    _clampViewport();
    _scrollPageTip = _pageAtViewport();
    super.markNeedsPaint();
    _notifyViewportChanged();
  }

  void _paintScrollBar(Canvas canvas) {
    if (compact || trimTrailingPageWhitespace && _maxScrollY == 0) {
      return;
    }
    canvas.drawRect(_vTrack, Paint()..color = const Color(0xFFE8E8E8));
    canvas.drawRRect(
      RRect.fromRectAndRadius(_vThumb, const Radius.circular(4)),
      Paint()..color = const Color(0xFF7A7A7A),
    );
    final int? tip = _scrollPageTip;
    if (tip == null) {
      return;
    }
    final label = '${tip + 1} / ${laidOut.pages.length}';
    if (_scrollTipPainter == null || label != _scrollTipLabel) {
      _scrollTipPainter?.dispose();
      _scrollTipLabel = label;
      _scrollTipPainter = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            color: Color(0xFFFFFFFF),
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
    }
    final painter = _scrollTipPainter!;
    final double tipW = painter.width + 16;
    final double tipH = painter.height + 10;
    final double tipX = (_vTrack.left - tipW - 8).clamp(
      8,
      size.width - tipW - 8,
    );
    final double tipY = (_vThumb.center.dy - tipH / 2).clamp(
      8,
      size.height - tipH - 8,
    );
    final RRect bubble = RRect.fromRectAndRadius(
      Rect.fromLTWH(tipX, tipY, tipW, tipH),
      const Radius.circular(4),
    );
    canvas.drawRRect(bubble, Paint()..color = const Color(0xE62B2B2B));
    painter.paint(canvas, Offset(tipX + 8, tipY + 5));
  }

  @override
  /// detach API.
  void detach() {
    _scrollMotion.stop();
    _stopSelectionScroll();
    _tap?.dispose();
    _pan?.dispose();
    _tap = null;
    _pan = null;
    super.detach();
  }

  void _ensureRecognizers() {
    _tap ??= TapGestureRecognizer(debugOwner: this)
      ..onTapUp = (details) {
        if (_tapCount == 1 &&
            !HardwareKeyboard.instance.isShiftPressed &&
            !_ctrlFollow) {
          _handleReviewTap(details.localPosition, details.globalPosition);
        }
      };
    _pan ??= PanGestureRecognizer(debugOwner: this)
      ..onUpdate = (DragUpdateDetails details) {
        if (_scrollDrag) {
          _dragScroll(details.delta);
          return;
        }
        if (_draggingVisual) {
          _dragVisual(details.delta);
          return;
        }
        if (_draggingFrame) {
          _dragFrame(details.delta);
          return;
        }
        if (_tableResize != null) {
          _dragTableEdge(details.delta);
          return;
        }
        if (_tableBand != null) {
          _extendDraggedSelection(details.localPosition);
          return;
        }
        if (_rulerDrag != null) {
          _dragRuler(details.localPosition);
          return;
        }
        if (_selectEquationAt(details.localPosition)) {
          return;
        }
        _extendDraggedSelection(details.localPosition);
      }
      ..onCancel = () {
        _stopSelectionScroll();
        _tableBand = null;
      }
      ..onEnd = (DragEndDetails details) {
        _stopSelectionScroll();
        if (_scrollDrag) {
          _scrollDrag = false;
          _scrollPageTip = null;
          super.markNeedsPaint();
          _notifyViewportChanged();
          return;
        }
        if (_draggingVisual) {
          onCommitVisualTransform?.call();
          _draggingVisual = false;
          _visualHandle = null;
        }
        if (_draggingFrame) {
          onCommitFrameTransform?.call();
          _draggingFrame = false;
          _frameHandle = null;
        }
        if (_tableResize != null) {
          onCommitTableResize?.call(_tableResize!.table);
          _tableResize = null;
        }
        if (_rulerDrag != null) {
          _finishRuler();
        }
        _tableBand = null;
      };
  }

  void _extendDraggedSelection(Offset pointer) {
    _updateDragSelection(pointer);
    if (compact ||
        _editingHeaderFooter ||
        _selectionScrollSpeed(pointer) == 0) {
      _stopSelectionScroll();
      return;
    }
    _selectionDragPointer = pointer;
    final ticker = _selectionScrollTicker ??= Ticker(_scrollDraggedSelection);
    if (!ticker.isActive) {
      _selectionScrollElapsed = Duration.zero;
      ticker.start();
    }
  }

  double _selectionScrollSpeed(Offset pointer) {
    final top = _showRulers ? WordRuler.size : 0.0;
    final edge = math.min(28.0, math.max(0.0, (size.height - top) / 4));
    if (pointer.dy < top + edge) {
      return -((top + edge - pointer.dy) * 13).clamp(0, 900).toDouble();
    }
    if (pointer.dy > size.height - edge) {
      return ((pointer.dy - (size.height - edge)) * 13)
          .clamp(0, 900)
          .toDouble();
    }
    return 0;
  }

  void _scrollDraggedSelection(Duration elapsed) {
    final pointer = _selectionDragPointer;
    if (pointer == null || !attached || !config.allowsSelection) {
      _stopSelectionScroll();
      return;
    }
    final micros = (elapsed - _selectionScrollElapsed).inMicroseconds.clamp(
      0,
      32000,
    );
    _selectionScrollElapsed = elapsed;
    if (micros == 0) return;
    final moved = _panViewport(
      Offset(0, _selectionScrollSpeed(pointer) * micros / 1000000),
    );
    if (moved.dy == 0) {
      _stopSelectionScroll();
      return;
    }
    _updateDragSelection(pointer);
  }

  void _updateDragSelection(Offset pointer) {
    final top = _showRulers && !compact ? WordRuler.size : 0.0;
    final hit = Offset(
      pointer.dx,
      pointer.dy.clamp(top, math.max(top, size.height - 1)),
    );
    if (_tableBand != null) {
      _extendTableBand(hit);
    } else {
      _placeCaret(hit, extend: true, drag: true);
    }
  }

  void _stopSelectionScroll() {
    _selectionDragPointer = null;
    _selectionScrollTicker?.stop();
  }

  bool get _zoomKeys =>
      HardwareKeyboard.instance.isControlPressed ||
      HardwareKeyboard.instance.isMetaPressed;

  int? _reportedViewportPage;
  double? _reportedViewportScale;

  void _notifyViewportChanged() {
    final callback = onViewportChanged;
    if (callback == null) {
      onChanged?.call();
      return;
    }
    final page = _pageAtViewport();
    final scale = viewport.scale;
    if (_reportedViewportPage == page && _reportedViewportScale == scale) {
      return;
    }
    _reportedViewportPage = page;
    _reportedViewportScale = scale;
    callback();
  }

  void _finishPointerScroll(Offset origin, double scale) {
    _clampViewport();
    if (origin == viewport.origin && scale == viewport.scale) return;
    final pointer = _hoverLocal;
    _scrollPageTip =
        _scrollDrag || (pointer != null && _vTrack.contains(pointer))
        ? _pageAtViewport()
        : null;
    super.markNeedsPaint();
    _notifyViewportChanged();
  }

  /// Zooms while keeping the page and in-page offset under [focal] fixed.
  /// Scaled origin alone would drift by the page gaps at each zoom step.
  void _zoomViewport(double factor, {Offset? focal}) {
    final double oldScale = _viewScale;
    if (oldScale <= 0) {
      viewport.setScale(viewport.scale * factor, focal: focal);
      return;
    }
    final double anchorY = focal?.dy ?? size.height * 0.35;
    final int page = laidOut.pageIndexAtContentY(
      viewport.origin.dy + anchorY,
      oldScale,
    );
    final double pageTop = laidOut.pageStackTop(page, oldScale);
    final double offset = viewport.origin.dy + anchorY - pageTop;
    viewport.setScale(viewport.scale * factor, focal: focal);
    final double nextPageTop = laidOut.pageStackTop(page, _viewScale);
    final double nextY =
        nextPageTop + offset * (_viewScale / oldScale) - anchorY;
    viewport.origin = Offset(viewport.origin.dx, nextY < 0 ? 0 : nextY);
  }

  void _applyWheelScroll(PointerScrollEvent event) {
    if (_zoomKeys) {
      _scrollMotion.stop();
      final origin = viewport.origin;
      final scale = viewport.scale;
      _zoomViewport(
        event.scrollDelta.dy > 0 ? 0.9 : 1.1,
        focal: event.localPosition,
      );
      _finishPointerScroll(origin, scale);
    } else {
      Offset delta = event.scrollDelta;
      if (HardwareKeyboard.instance.isShiftPressed &&
          delta.dx.abs() < delta.dy.abs()) {
        delta = Offset(delta.dy, 0);
      }
      _scrollMotion.scroll(
        delta,
        precise: event.kind == ui.PointerDeviceKind.trackpad,
      );
    }
  }

  Offset _panViewport(Offset delta) {
    final origin = viewport.origin;
    final scale = viewport.scale;
    viewport.pan(delta);
    _finishPointerScroll(origin, scale);
    return viewport.origin - origin;
  }

  void _applyPanZoom(PointerPanZoomUpdateEvent event) {
    if (_zoomKeys || (event.scale - _panZoomScale).abs() > 0.02) {
      _scrollMotion.stop();
      final origin = viewport.origin;
      final scale = viewport.scale;
      final double current = _panZoomScale == 0 ? 1 : _panZoomScale;
      _zoomViewport(event.scale / current, focal: event.localPosition);
      _panZoomScale = event.scale == 0 ? current : event.scale;
      _finishPointerScroll(origin, scale);
    } else {
      _scrollMotion.panTrackpad(-event.localPanDelta, event.timeStamp);
    }
  }

  @override
  /// handleEvent API.
  void handleEvent(PointerEvent event, covariant BoxHitTestEntry entry) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _stopSelectionScroll();
    }
    if (event is PointerDownEvent || event is PointerScrollInertiaCancelEvent) {
      _scrollMotion.stop();
    }
    if (compact &&
        (event is PointerScrollEvent ||
            event is PointerPanZoomStartEvent ||
            event is PointerPanZoomUpdateEvent ||
            event is PointerPanZoomEndEvent)) {
      return;
    }
    if (event is PointerScrollEvent) {
      if (trimTrailingPageWhitespace &&
          !_zoomKeys &&
          _maxScrollY == 0 &&
          _contentSize.width <= size.width) {
        return;
      }
      GestureBinding.instance.pointerSignalResolver.register(event, (
        PointerSignalEvent signal,
      ) {
        if (signal is PointerScrollEvent) {
          _applyWheelScroll(signal);
        }
      });
      return;
    }
    if (event is PointerPanZoomStartEvent) {
      _scrollMotion.beginTrackpad(event.timeStamp);
      _panZoomScale = 1;
      return;
    }
    if (event is PointerPanZoomUpdateEvent) {
      _applyPanZoom(event);
      return;
    }
    if (event is PointerPanZoomEndEvent) {
      _scrollMotion.endTrackpad(event.timeStamp);
      _panZoomScale = 1;
      _scrollPageTip = null;
      super.markNeedsPaint();
      return;
    }
    if (event is PointerHoverEvent || event is PointerMoveEvent) {
      _hoverLocal = event.localPosition;
      _rulerHover = _inRuler(event.localPosition)
          ? _rulerHit(event.localPosition)
          : null;
      if (!compact && _vTrack.contains(event.localPosition)) {
        _scrollPageTip = _pageAtViewport();
      } else if (!_scrollDrag) {
        _scrollPageTip = null;
      }
      super.markNeedsPaint();
    }
    if (event is PointerDownEvent &&
        !compact &&
        _vTrack.contains(event.localPosition)) {
      _scrollDrag = true;
      _jumpScroll(event.localPosition);
      _ensureRecognizers();
      _pan!.addPointer(event);
      super.markNeedsPaint();
      _notifyViewportChanged();
      return;
    }
    if (!config.allowsSelection) {
      return;
    }
    if (event is PointerDownEvent) {
      if (event.buttons == kSecondaryMouseButton) {
        _handleContext(event);
        return;
      }
      if (_tryRuler(event.localPosition)) {
        _ensureRecognizers();
        _pan!.addPointer(event);
        return;
      }
      if (_tryTableHandle(event.localPosition)) {
        return;
      }
      if (_tryTableResize(event.localPosition)) {
        _ensureRecognizers();
        _pan!.addPointer(event);
        return;
      }
      if (_tryInsertHandle(event.localPosition)) {
        return;
      }
      if (_tryTableBand(event.localPosition)) {
        _ensureRecognizers();
        _pan!.addPointer(event);
        return;
      }
      _ensureRecognizers();
      _tap!.addPointer(event);
      _pan!.addPointer(event);
      _handleClick(event.localPosition);
    }
  }

  bool _inRuler(Offset local) {
    return _showRulers &&
        !compact &&
        (local.dy <= WordRuler.size || local.dx <= WordRuler.size);
  }

  /// Page the sticky rulers follow: the caret's page (active), not merely
  /// whichever sheet sits under the top of the viewport.
  int _activeRulerPageIndex(LaidOutLine? caretLine) {
    if (laidOut.pages.isEmpty) {
      return 0;
    }
    if (caretLine != null &&
        caretLine.pageIndex >= 0 &&
        caretLine.pageIndex < laidOut.pages.length) {
      return caretLine.pageIndex;
    }
    return laidOut
        .pageIndexAtContentY(
          viewport.origin.dy + WordRuler.size + 8,
          _viewScale,
        )
        .clamp(0, laidOut.pages.length - 1);
  }

  _RulerView _rulerView() {
    final useBodySource =
        bodyLayoutIsCurrent && !_editingHeaderFooter && storyParagraphs == null;
    late final story = storyParagraphs ?? _bodyParagraphsForPaint;
    WmlParagraph? paragraphAt(int index) =>
        story.isEmpty ? null : story[index.clamp(0, story.length - 1)];

    final caretIndex = caret.paragraphIndex;
    final caretParagraph =
        (useBodySource && caretIndex >= 0
            ? laidOut.firstBodyLine(caretIndex)?.line.sourceParagraph
            : null) ??
        paragraphAt(caretIndex);
    final caretLine = _lineForParagraph(caretParagraph);
    final pageIndex = _activeRulerPageIndex(caretLine);
    final page = laidOut.pages.isEmpty ? null : laidOut.pages[pageIndex];
    final sections = document.sections;
    final section = sections.isEmpty
        ? WmlSection()
        : sections[(page?.sectionIndex ?? 0).clamp(0, sections.length - 1)];
    final focus = page == null
        ? null
        : WordRuler.pickFocusLine(
            activePageIndex: pageIndex,
            caretLine: caretLine,
            pageLines: _editingHeaderFooter
                ? (editingFooter ? page.footer : page.header)
                : page.lines,
          );
    final para = focus == null || focus.paragraphIndex == caretIndex
        ? caretParagraph
        : (useBodySource && focus.paragraphIndex >= 0
                  ? focus.sourceParagraph
                  : null) ??
              paragraphAt(focus.paragraphIndex);
    // A fallback line supplies geometry for an empty or hidden caret
    // paragraph. The ruler still shows the settings the dialog edits.
    final properties = (caretParagraph ?? para)?.properties;
    final WmlIndent indent =
        _rulerIndent ?? properties?.indent ?? const WmlIndent();
    final List<WmlTabStop> tabs = _rulerTabs ?? properties?.tabs ?? const [];
    final WmlPageMargins margins = _rulerMargins ?? section.margins;
    final bool rtl =
        properties?.rightToLeft == true || properties?.bidiBaseLevel == 1;
    final ({double left, double right}) box = _rulerContentBox(
      section,
      para,
      focus: focus,
      pageIndex: pageIndex,
    );
    return _RulerView(
      pageLeft: _pageLeftPx() - viewport.origin.dx,
      pageTop: laidOut.pageStackTop(pageIndex, _viewScale) - viewport.origin.dy,
      scale: _viewScale,
      pageWidth: section.pageSize.width,
      pageHeight: section.pageSize.height,
      margins: margins,
      indent: indent,
      tabs: tabs,
      rtl: rtl,
      contentLeft: box.left,
      contentRight: box.right,
    );
  }

  ({double left, double right}) _rulerContentBox(
    WmlSection section,
    WmlParagraph? para, {
    LaidOutLine? focus,
    required int pageIndex,
  }) {
    final LaidOutLine? line = focus ?? _lineForParagraph(para);
    final selectedOnPage = _frameOnPage(selectedFrame, pageIndex);
    final hasLineBox = line != null && line.boxWidth > 0;
    // The selected frame and actual line box take precedence over fallbacks.
    // Avoid walking the model and every page's table boxes when either wins.
    final needsFallback =
        !hasLineBox && (selectedOnPage == null || !(selectedOnPage.width > 12));
    final cell = needsFallback
        ? _cellBoxForParagraph(line?.paragraphIndex ?? caret.paragraphIndex)
        : null;
    final frame =
        selectedOnPage ??
        (needsFallback && !(cell != null && cell.width > 0)
            ? _frameContaining(para)
            : null);
    var columnIndex = 0;
    if (needsFallback && section.resolvedColumnCount > 1) {
      final double probe = line != null && line.boxWidth > 0
          ? line.boxX
          : line?.x ?? section.margins.left;
      columnIndex = _columnIndexForX(section, probe);
    }
    final table = cell?.table;
    final rowIndex = cell?.tableRow;
    var cellInsets = table?.properties.cellInsets;
    if (table != null &&
        cellInsets != null &&
        rowIndex != null &&
        rowIndex >= 0 &&
        rowIndex < table.rows.length) {
      final row = table.rows[rowIndex];
      cellInsets = WordTableRowInsets(table, defaults: cellInsets).at(rowIndex);
      final column = cell?.tableCol;
      if (column != null && column >= 0 && column < row.cells.length) {
        cellInsets = row.cells[column].resolveInsets(
          cellInsets,
          rightToLeft: table.properties.rightToLeft,
        );
      }
    }
    return WordRuler.paragraphContentBox(
      margins: section.margins,
      pageWidth: section.pageSize.width,
      lineBoxX: hasLineBox ? line.boxX : null,
      lineBoxWidth: hasLineBox ? line.boxWidth : null,
      cellX: cell?.x,
      cellWidth: cell?.width,
      cellInsets: cellInsets,
      frameX: frame?.pageX(section),
      frameWidth: frame?.width,
      frameInsetLeft: frame?.insetLeft ?? LaidOutLine.framePad,
      frameInsetRight: frame?.insetRight ?? LaidOutLine.framePad,
      columnCount: section.resolvedColumnCount,
      columnIndex: columnIndex,
      columnWidth: section.columnWidthAt(columnIndex),
      columnX: section.columnOriginX(columnIndex),
      columnSpace: section.columnSpace,
      preferFrame: selectedOnPage != null,
    );
  }

  WmlFrame? _frameOnPage(WmlFrame? frame, int pageIndex) {
    if (frame == null || pageIndex < 0 || pageIndex >= laidOut.pages.length) {
      return null;
    }
    for (final LaidOutBox box in laidOut.pages[pageIndex].frames) {
      if (identical(box.frame, frame)) {
        return frame;
      }
    }
    return null;
  }

  LaidOutLine? _lineForParagraph(WmlParagraph? para) {
    if (para == null) return null;
    final int index = caret.paragraphIndex;
    LaidOutLine? first;
    bool matches(LaidOutPage page, LaidOutLine line) {
      if (line.paragraphIndex != index ||
          (line.sourceParagraph != null &&
              !identical(line.sourceParagraph, para))) {
        return false;
      }
      first ??= line;
      return _caretIsOnLine(
        line,
        lastOfParagraph: _isLastParagraphLine(page, line),
      );
    }

    if (!_editingHeaderFooter) {
      for (final (:page, :line) in laidOut.bodyLinesOf(index)) {
        if (matches(page, line)) return line;
      }
    } else {
      for (final page in laidOut.pages) {
        for (final line in [
          if (editingHeader) ...page.header,
          if (editingFooter) ...page.footer,
        ]) {
          if (matches(page, line)) return line;
        }
      }
    }
    return first;
  }

  LaidOutBox? _cellBoxForParagraph(int paraIndex) {
    // Header/footer paragraph indices belong to a separate story. A body
    // table at the same index cannot supply that story's ruler bounds.
    if (_editingHeaderFooter) return null;
    for (final LaidOutPage page in laidOut.pages) {
      for (final LaidOutBox box in page.frames) {
        if (box.table == null) {
          continue;
        }
        final int? start = box.paragraphIndex;
        if (start == null) {
          continue;
        }
        final int end = box.paragraphEnd ?? start;
        if (paraIndex >= start && paraIndex <= end) {
          return box;
        }
      }
    }
    return null;
  }

  int _columnIndexForX(WmlSection section, double pageX) {
    var best = 0;
    for (int i = 0; i < section.resolvedColumnCount; i++) {
      if (pageX >= section.columnOriginX(i) - 1) {
        best = i;
      }
    }
    return best;
  }

  WmlFrame? _frameContaining(WmlParagraph? target) {
    if (target == null) return null;
    WmlFrame? result;
    for (final section in document.sections) {
      for (final block in WordTree.descendants(section.blocks)) {
        if (block is WmlFrame &&
            WordTree.paragraphs(
              block.blocks,
            ).any((p) => identical(p, target))) {
          // Descendants follow their parent, so the innermost frame wins.
          result = block;
        }
      }
    }
    return result;
  }

  RulerHit? _rulerHit(Offset local) {
    final _RulerView view = _rulerView();
    return WordRuler.hit(
      local: local,
      view: size,
      pageLeft: view.pageLeft,
      pageTop: view.pageTop,
      scale: view.scale,
      pageWidth: view.pageWidth,
      pageHeight: view.pageHeight,
      margins: view.margins,
      indent: view.indent,
      tabs: view.tabs,
      rtl: view.rtl,
      contentLeft: view.contentLeft,
      contentRight: view.contentRight,
    );
  }

  bool _tryRuler(Offset local) {
    if (!_inRuler(local) || !config.allowsMutation) {
      return false;
    }
    final RulerHit? hit = _rulerHit(local);
    if (hit == null) {
      return false;
    }
    final _RulerView view = _rulerView();
    _rulerDown = local;
    _rulerIndent = view.indent;
    _rulerTabs = List<WmlTabStop>.from(view.tabs);
    _rulerMargins = view.margins;
    onBeginRulerEdit?.call();
    if (hit.kind == RulerHitKind.track && local.dy <= WordRuler.size) {
      final bool snapOff = HardwareKeyboard.instance.isAltPressed;
      final double px = _snapRuler(
        WordRuler.pageX(local.dx, pageLeft: view.pageLeft, scale: view.scale),
        disable: snapOff,
      );
      final double pos = WordRuler.tabPosition(
        pageX: px,
        margins: view.margins,
        pageWidth: view.pageWidth,
        rtl: view.rtl,
        contentLeft: view.contentLeft,
        contentRight: view.contentRight,
      );
      _rulerTabs = <WmlTabStop>[..._rulerTabs!, WmlTabStop(position: pos)];
      _rulerCreatedTab = true;
      _rulerDrag = RulerHit(RulerHitKind.tab, tabIndex: _rulerTabs!.length - 1);
      onPreviewRulerEdit?.call(WordRulerEdit(tabs: _rulerTabs));
    } else {
      _rulerCreatedTab = false;
      _rulerDrag = hit;
      if (hit.isLeftFamily || hit.kind == RulerHitKind.rightIndent) {
        final (x, _) = WordRuler.guideLocal(
          active: hit,
          pageLeft: view.pageLeft,
          pageTop: view.pageTop,
          scale: view.scale,
          pageWidth: view.pageWidth,
          pageHeight: view.pageHeight,
          margins: view.margins,
          indent: view.indent,
          tabs: view.tabs,
          rtl: view.rtl,
          contentLeft: view.contentLeft,
          contentRight: view.contentRight,
        );
        _indentDragPosition = (
          pointerX: local.dx,
          pageX: WordRuler.pageX(
            x ?? local.dx,
            pageLeft: view.pageLeft,
            scale: view.scale,
          ),
        );
      }
    }
    markNeedsPaint();
    return true;
  }

  void _dragRuler(Offset local) {
    final RulerHit? drag = _rulerDrag;
    if (drag == null) {
      return;
    }
    final _RulerView view = _rulerView();
    final bool snapOff = HardwareKeyboard.instance.isAltPressed;
    if (drag.kind == RulerHitKind.tab) {
      if ((local.dy - WordRuler.size).abs() > 28 && local.dy > WordRuler.size) {
        final int? i = drag.tabIndex;
        if (i != null &&
            _rulerTabs != null &&
            i >= 0 &&
            i < _rulerTabs!.length) {
          _rulerTabs = <WmlTabStop>[
            for (int t = 0; t < _rulerTabs!.length; t++)
              if (t != i) _rulerTabs![t],
          ];
          _rulerDrag = const RulerHit(RulerHitKind.track);
          _rulerReadout = null;
          onPreviewRulerEdit?.call(WordRulerEdit(tabs: _rulerTabs));
        }
        markNeedsPaint();
        return;
      }
      final double px = _snapRuler(
        WordRuler.pageX(local.dx, pageLeft: view.pageLeft, scale: view.scale),
        disable: snapOff,
      );
      final double pos = WordRuler.tabPosition(
        pageX: px,
        margins: view.margins,
        pageWidth: view.pageWidth,
        rtl: view.rtl,
        contentLeft: view.contentLeft,
        contentRight: view.contentRight,
      );
      final int i = drag.tabIndex ?? 0;
      if (_rulerTabs != null && i >= 0 && i < _rulerTabs!.length) {
        final WmlTabStop old = _rulerTabs![i];
        _rulerTabs = <WmlTabStop>[
          for (int t = 0; t < _rulerTabs!.length; t++)
            if (t == i)
              WmlTabStop(
                position: pos,
                alignment: old.alignment,
                leader: old.leader,
              )
            else
              _rulerTabs![t],
        ];
        _rulerReadout = _rulerLabel(pos);
        onPreviewRulerEdit?.call(WordRulerEdit(tabs: _rulerTabs));
      }
      markNeedsPaint();
      return;
    }
    if (drag.kind == RulerHitKind.marginLeft ||
        drag.kind == RulerHitKind.marginRight ||
        drag.kind == RulerHitKind.marginTop ||
        drag.kind == RulerHitKind.marginBottom) {
      final double pos =
          drag.kind == RulerHitKind.marginTop ||
              drag.kind == RulerHitKind.marginBottom
          ? _snapRuler(
              WordRuler.pageY(
                local.dy,
                pageTop: view.pageTop,
                scale: view.scale,
              ),
              disable: snapOff,
            )
          : _snapRuler(
              WordRuler.pageX(
                local.dx,
                pageLeft: view.pageLeft,
                scale: view.scale,
              ),
              disable: snapOff,
            );
      _rulerMargins = WordRuler.applyMarginDrag(
        margins: _rulerMargins ?? view.margins,
        kind: drag.kind,
        pagePos: pos,
        pageWidth: view.pageWidth,
        pageHeight: view.pageHeight,
      );
      _rulerReadout = _rulerLabel(pos);
      onPreviewRulerEdit?.call(WordRulerEdit(margins: _rulerMargins));
      markNeedsPaint();
      return;
    }
    final previous = _indentDragPosition;
    if (previous == null) return;
    // Option bypasses snapping. With Shift also held, each pointer movement
    // moves the marker a quarter as far, without changing its position when
    // either modifier is pressed or released.
    final fine = snapOff && HardwareKeyboard.instance.isShiftPressed;
    final position =
        previous.pageX +
        (local.dx - previous.pointerX) / view.scale * (fine ? 0.25 : 1);
    _indentDragPosition = (pointerX: local.dx, pageX: position);
    final origin = view.rtl ? view.contentRight : view.contentLeft;
    final double px = origin + _snapRuler(position - origin, disable: snapOff);
    _rulerIndent = WordRuler.applyIndentDrag(
      indent: _rulerIndent ?? view.indent,
      kind: drag.kind,
      pageX: px,
      margins: view.margins,
      pageWidth: view.pageWidth,
      rtl: view.rtl,
      contentLeft: view.contentLeft,
      contentRight: view.contentRight,
    );
    _rulerReadout = WordRuler.measurementLabel(
      view.rtl ? view.contentRight - px : px - view.contentLeft,
      unit: config.lengthUnit,
      fractionDigits: snapOff ? 3 : 2,
    );
    onPreviewRulerEdit?.call(WordRulerEdit(indent: _rulerIndent));
    markNeedsPaint();
  }

  void _finishRuler() {
    final RulerHit? drag = _rulerDrag;
    final Offset? down = _rulerDown;
    if (!_rulerCreatedTab &&
        drag?.kind == RulerHitKind.tab &&
        down != null &&
        _hoverLocal != null &&
        (_hoverLocal! - down).distance < 3 &&
        _rulerTabs != null &&
        drag!.tabIndex != null &&
        drag.tabIndex! < _rulerTabs!.length) {
      final WmlTabStop old = _rulerTabs![drag.tabIndex!];
      _rulerTabs = <WmlTabStop>[
        for (int t = 0; t < _rulerTabs!.length; t++)
          if (t == drag.tabIndex)
            WmlTabStop(
              position: old.position,
              alignment: WordRuler.cycleAlignment(old.alignment),
              leader: old.leader,
            )
          else
            _rulerTabs![t],
      ];
      onPreviewRulerEdit?.call(WordRulerEdit(tabs: _rulerTabs));
    }
    onCommitRulerEdit?.call();
    _rulerDrag = null;
    _rulerDown = null;
    _indentDragPosition = null;
    _rulerIndent = null;
    _rulerTabs = null;
    _rulerMargins = null;
    _rulerReadout = null;
    _rulerCreatedTab = false;
    markNeedsPaint();
    onChanged?.call();
  }

  double _pageLeftPx() {
    if (compact) {
      return 0;
    }
    final double pageW = _maxPageWidthPt * _viewScale;
    final double viewW = math.max(0, size.width - _scrollBar);
    if (viewW > pageW + _pageSideGutter * 2) {
      return (viewW - pageW) / 2;
    }
    return _pageSideGutter;
  }

  /// Local position of [point] (page points) on page [page]: the inverse
  /// of pointer hit testing, for anchoring host overlays and tests.
  Offset windowForPagePoint(int page, Offset point) {
    if (compact) {
      return point;
    }
    final double scale = _viewScale;
    final top = laidOut.pageStackTop(
      page.clamp(0, laidOut.pages.length),
      scale,
    );
    return Offset(
      point.dx * scale + _pageLeftPx() - viewport.origin.dx,
      point.dy * scale + top - viewport.origin.dy,
    );
  }

  /// Context at the current text caret for keyboard-invoked review menus.
  ///
  /// [proofingOffset] may identify the start of a selected finding while the
  /// menu remains anchored to the visual caret. Only the menu position is
  /// clamped when the caret is offscreen; the source, selection, viewport and
  /// layout are left unchanged. An unavailable or mismatched story has no hit.
  ///
  /// [useBodyLineIndex] is for controller-owned layouts whose line lists have
  /// not been modified since pagination.
  OfficeContextHit? contextHitForCaret({
    int? proofingOffset,
    bool useBodyLineIndex = false,
  }) {
    if (!attached ||
        !hasSize ||
        size.isEmpty ||
        !size.width.isFinite ||
        !size.height.isFinite ||
        laidOut.pages.isEmpty ||
        (editingHeader && editingFooter)) {
      return null;
    }
    final paragraphIndex = caret.paragraphIndex;
    if (paragraphIndex < 0) return null;
    final story = storyParagraphs;
    final paragraph = story != null
        ? paragraphIndex < story.length
              ? story[paragraphIndex]
              : null
        : _editingHeaderFooter
        ? null
        : document.paragraphs.skip(paragraphIndex).firstOrNull;
    if (paragraph == null) return null;
    final textLength = paragraph.text.length;
    final sourceOffset = proofingOffset ?? caret.logicalIndex;
    if (caret.logicalIndex < 0 ||
        caret.logicalIndex > textLength ||
        sourceOffset < 0 ||
        sourceOffset > textLength) {
      return null;
    }

    final bodyStory = story == null && !_editingHeaderFooter;
    LaidOutPage? caretPage;
    LaidOutLine? caretLine;
    Offset? anchor;
    var nearestDistance = double.infinity;
    for (final (:pageIndex, :line) in _contextLines(
      paragraphIndex,
      useBodyLineIndex: useBodyLineIndex && bodyStory,
    )) {
      if (line.pageIndex != pageIndex ||
          line.paragraphIndex != paragraphIndex ||
          !identical(line.sourceParagraph, paragraph) ||
          !_caretIsOnLine(
            line,
            lastOfParagraph: bodyStory
                ? _isLastParagraphLine(laidOut.pages[pageIndex], line)
                : line.glyphs.isEmpty ||
                      CaretEngine.logicalSpan(line).max == textLength,
          )) {
        continue;
      }
      final stem = _caretPaintRect(
        line,
        paragraphRtl: _paragraphRtl(
          paragraphIndex,
          line: line,
          sourceParagraph:
              !_editingHeaderFooter &&
                  story == null &&
                  !line.isFooter &&
                  (line.overlayText == null || line.glyphs.isNotEmpty)
              ? paragraph
              : null,
        ),
      );
      final position = windowForPagePoint(pageIndex, stem.bottomLeft);
      if (!position.dx.isFinite || !position.dy.isFinite) continue;
      final visiblePosition = Offset(
        position.dx.clamp(0.0, math.max(0.0, size.width - 1)),
        position.dy.clamp(0.0, math.max(0.0, size.height - 1)),
      );
      final distance = (position - visiblePosition).distanceSquared;
      // Repeated headers/footers share source identity. Prefer the visible
      // occurrence, without revealing another page or moving its caret.
      if (distance < nearestDistance) {
        nearestDistance = distance;
        caretPage = laidOut.pages[pageIndex];
        caretLine = line;
        anchor = visiblePosition;
      }
    }
    if (caretPage == null || caretLine == null || anchor == null) return null;
    final globalPosition = localToGlobal(anchor);
    if (!globalPosition.dx.isFinite || !globalPosition.dy.isFinite) return null;

    var cell = caretPage.frames.isEmpty
        ? null
        : _cellForLine(
            caretPage,
            caretLine,
            containingFrame: _frameContaining(paragraph),
          );
    if (cell != null) {
      final table = cell.table;
      final row = cell.tableRow;
      final column = cell.tableCol;
      if (table == null ||
          row == null ||
          row < 0 ||
          row >= table.rows.length ||
          column == null ||
          column < 0 ||
          column >= table.rows[row].cells.length ||
          !WordTree.paragraphs(
            table.rows[row].cells[column].blocks,
          ).any((candidate) => identical(candidate, paragraph))) {
        cell = null;
      }
    }

    WmlRun? caretRun;
    var runEnd = 0;
    for (final inline in paragraph.inlines) {
      if (inline is! WmlRun) continue;
      caretRun = inline;
      runEnd += inline.text.length;
      if (caret.logicalIndex < runEnd) break;
    }
    final link = caretRun?.hyperlink ?? caretLine.hyperlink;
    int? commentId;
    for (final id in caretRun?.commentIds.reversed ?? const <int>[]) {
      if (WordComment.byId(document, id) != null) {
        commentId = id;
        break;
      }
    }
    return OfficeContextHit(
      kind: cell != null
          ? OfficeContextKind.table
          : commentId != null
          ? OfficeContextKind.comment
          : link != null
          ? OfficeContextKind.hyperlink
          : OfficeContextKind.document,
      globalPosition: globalPosition,
      paragraph: paragraph,
      proofingOffset: sourceOffset,
      table: cell?.table,
      tableRow: cell?.tableRow,
      tableCol: cell?.tableCol,
      link: link,
      commentId: commentId,
    );
  }

  Iterable<({int pageIndex, LaidOutLine line})> _contextLines(
    int paragraphIndex, {
    required bool useBodyLineIndex,
  }) sync* {
    if (useBodyLineIndex) {
      for (final entry in laidOut.bodyLineLocationsOf(paragraphIndex)) {
        yield (pageIndex: entry.position.page, line: entry.line);
      }
      return;
    }
    for (final (pageIndex, page) in laidOut.pages.indexed) {
      final lines = editingFooter
          ? page.footer
          : editingHeader
          ? page.header
          : page.lines;
      for (final line in lines) {
        if (line.paragraphIndex == paragraphIndex) {
          yield (pageIndex: pageIndex, line: line);
        }
      }
    }
  }

  (int, Offset) _hitPage(Offset window) {
    if (compact) return (0, window);
    final scale = _viewScale;
    final x = (window.dx + viewport.origin.dx - _pageLeftPx()) / scale;
    final y = window.dy + viewport.origin.dy;
    // The nearest sheet owns its half of the inter-page gap.
    final page = laidOut.pageIndexAtContentY(y, scale);
    return (page, Offset(x, (y - laidOut.pageStackTop(page, scale)) / scale));
  }

  void _handleClick(Offset window) {
    final bool extend = HardwareKeyboard.instance.isShiftPressed;
    final int taps = extend ? 1 : _countTap(window);
    final (int page, Offset local) = _hitPage(window);
    _fitPageAt(page);
    if (page >= 0 && page < laidOut.pages.length) {
      final bool? chromeFooter = _chromeHit(laidOut.pages[page], local);
      if (taps >= 2 && chromeFooter != null && config.allowsMutation) {
        onBeginHeaderFooterEdit?.call(page, footer: chromeFooter);
        markNeedsPaint();
        onChanged?.call();
        return;
      }
      if (_editingHeaderFooter) {
        if (chromeFooter != null &&
            ((chromeFooter && editingFooter) ||
                (!chromeFooter && editingHeader))) {
          if (!_pageUsesHeaderFooterStory(laidOut.pages[page])) {
            // A first/even page or another section can show a different
            // story with the same paragraph indices. Switch before typing.
            if (onBeginHeaderFooterEdit == null) return;
            onBeginHeaderFooterEdit!.call(page, footer: chromeFooter);
          }
          _placeChromeCaret(laidOut.pages[page], local, extend: extend);
          markNeedsPaint();
          onChanged?.call();
          return;
        }
        onEndHeaderFooterEdit?.call();
      }
      if (_tryTableHandle(window)) {
        return;
      }
      if (_selectEquationAt(window)) {
        return;
      }
      final WmlHyperlink? link = _linkAt(laidOut.pages[page], local);
      if (link != null && _ctrlFollow) {
        onFollowLink?.call(link);
        markNeedsPaint();
        onChanged?.call();
        return;
      }
      final int? commentId = _commentIdAt(laidOut.pages[page], local);
      onSelectComment?.call(commentId);
      if (_trySelectedVisualHandle(page, local)) {
        return;
      }
      if (_trySelectedFrameHandle(page, local)) {
        return;
      }
      final LaidOutBox? visualBox = _visualAt(laidOut.pages[page], local);
      final OfficeVisual? visual = visualBox?.visual;
      if (visual != null) {
        if (extend) {
          onExtendThroughVisual?.call(visual);
        } else {
          onSelectVisual?.call(visual);
        }
        if (_arrangesObjects && !extend) {
          final int? handle = visualBox == null
              ? null
              : TransformHandles(
                  Rect.fromLTWH(
                    visualBox.x,
                    visualBox.y,
                    visualBox.width,
                    visualBox.height,
                  ),
                ).hit(local, radius: 14);
          _visualHandle = handle ?? 9;
          _draggingVisual = true;
          onBeginVisualTransform?.call();
        }
        markNeedsPaint();
        onChanged?.call();
        return;
      }
      final LaidOutBox? frameBox = _frameAt(laidOut.pages[page], local);
      final WmlFrame? frame = frameBox?.frame;
      if (frame != null) {
        if (taps >= 2) {
          onEditFrame?.call(frame);
          _placeCaret(window, extend: extend, notify: false);
        } else if (editingFrame && identical(frame, selectedFrame)) {
          _placeCaret(window, extend: extend, notify: false);
        } else {
          onSelectFrame?.call(frame);
          if (_arrangesObjects && !extend) {
            final int? handle = TransformHandles(
              Rect.fromLTWH(
                frameBox!.x,
                frameBox.y,
                frameBox.width,
                frameBox.height,
              ),
            ).hit(local, radius: 14, showRotate: false);
            _frameHandle = handle ?? 9;
            _draggingFrame = true;
            onBeginFrameTransform?.call();
          }
        }
        markNeedsPaint();
        onChanged?.call();
        return;
      }
    }
    onSelectVisual?.call(null);
    onSelectFrame?.call(null);
    onSelectEquation?.call(null, null, null);
    onSelectTable?.call(null);
    _placeCaret(window, extend: extend, notify: false);
    if (!extend) {
      final String text = _paragraphText();
      if (taps >= 3) {
        caret.selectParagraph(text);
      } else if (taps == 2) {
        caret.selectWord(text, caret.logicalIndex);
      }
    }
    markNeedsPaint();
    onChanged?.call();
  }

  int _countTap(Offset window) {
    final DateTime now = DateTime.now();
    final bool chained =
        _lastTapAt != null &&
        now.difference(_lastTapAt!) <= kDoubleTapTimeout &&
        _lastTapPos != null &&
        (window - _lastTapPos!).distance <= kDoubleTapSlop;
    _tapCount = chained ? _tapCount + 1 : 1;
    if (_tapCount > 3) {
      _tapCount = 1;
    }
    _lastTapAt = now;
    _lastTapPos = window;
    return _tapCount;
  }

  String _paragraphText() {
    final List<WmlParagraph> paras =
        storyParagraphs ?? document.paragraphs.toList();
    if (paras.isEmpty) {
      return '';
    }
    return paras[caret.paragraphIndex.clamp(0, paras.length - 1)].text;
  }

  bool? _chromeHit(LaidOutPage page, Offset local) {
    // A compact story surface has no page chrome. Its first lines can still
    // overlap the layout's default header band.
    if (compact) return null;
    if (page.footerBand.contains(local.dx, local.dy)) {
      return true;
    }
    if (page.headerBand.contains(local.dx, local.dy)) {
      return false;
    }
    return null;
  }

  void _placeChromeCaret(
    LaidOutPage page,
    Offset local, {
    required bool extend,
  }) {
    final List<LaidOutLine> story = editingFooter ? page.footer : page.header;
    LaidOutLine? line = _nearestChromeLine(story, local);
    if (line == null && story.isNotEmpty) {
      line = story.last;
    }
    if (line != null) {
      final displayedOffset = _hitOffsetOnLine(line, local);
      final sourceOffset = line.proofingOffsetAt(displayedOffset);
      if (sourceOffset == null) return;
      caret.paragraphIndex = line.paragraphIndex;
      caret.logicalIndex = sourceOffset;
    } else {
      caret.paragraphIndex = 0;
      caret.logicalIndex = 0;
    }
    if (!extend) {
      caret.collapseSelection();
    }
    caret.resetBlink();
  }

  LaidOutLine? _nearestChromeLine(List<LaidOutLine> lines, Offset local) {
    LaidOutLine? best;
    var bestScore = double.infinity;
    for (final LaidOutLine line in lines) {
      final bool inY = local.dy >= line.y && local.dy <= line.y + line.height;
      final double lineW = line.width < 8 ? 8 : line.width;
      if (inY && local.dx >= line.x && local.dx <= line.x + lineW) {
        return line;
      }
      final double xDist = local.dx < line.x
          ? line.x - local.dx
          : (local.dx > line.x + lineW ? local.dx - (line.x + lineW) : 0);
      final double yDist = inY
          ? 0
          : (local.dy < line.y
                ? line.y - local.dy
                : local.dy - (line.y + line.height));
      final double score = yDist * 10000 + xDist;
      if (score < bestScore) {
        bestScore = score;
        best = line;
      }
    }
    return best;
  }

  /// notify API.
  void _placeCaret(
    Offset window, {
    required bool extend,
    bool notify = true,
    bool drag = false,
  }) {
    final (int page, Offset local) = _hitPage(window);
    _fitPageAt(page);
    if (page < 0 || page >= laidOut.pages.length) {
      return;
    }
    final LaidOutPage laidPage = laidOut.pages[page];
    if (extend) {
      final box = _visualAt(laidPage, local);
      if (box != null && box.visual != null) {
        if (drag && box.isRepeatedTableHeader) return;
        onExtendThroughVisual?.call(box.visual!);
        if (notify) {
          markNeedsPaint();
          onChanged?.call();
        }
        return;
      }
    }
    if (_editingHeaderFooter) {
      // A drag may extend within repeated occurrences of this source story,
      // but never across unrelated first/even/default stories.
      if (!_pageUsesHeaderFooterStory(laidPage)) return;
      _placeChromeCaret(laidPage, local, extend: extend);
      if (notify) {
        markNeedsPaint();
        onChanged?.call();
      }
      return;
    }
    final LaidOutBox? cell = _cellAt(laidPage, local);
    final LaidOutLine? line = _lineAt(laidPage, local);
    if (drag &&
        (cell?.isRepeatedTableHeader == true ||
            line?.isRepeatedTableHeader == true)) {
      return;
    }
    final previous = (caret.paragraphIndex, caret.logicalIndex);
    if (line != null && line.paragraphIndex < 0) {
      return;
    }
    if (line != null) {
      caret.paragraphIndex = line.paragraphIndex;
      caret.logicalIndex = _hitOffsetOnLine(line, local);
    } else if (cell?.paragraphIndex != null) {
      caret.paragraphIndex = cell!.paragraphIndex!;
      caret.logicalIndex = 0;
    } else {
      caret.logicalIndex = 0;
    }
    caret.preferVisualLine(line);
    if (drag && previous == (caret.paragraphIndex, caret.logicalIndex)) return;
    if (!extend) {
      caret.collapseSelection();
    }
    caret.resetBlink();
    if (notify) {
      markNeedsPaint();
      onChanged?.call();
    }
  }

  /// Preload the canvas cache from the pixels already decoded by image import.
  void primeDroppedPicture(Uint8List bytes, ui.Image image) =>
      _images.prime(bytes, image);

  /// Body paragraph at the supplied window position.
  WmlParagraph? bodyParagraphAt(Offset globalPosition) =>
      pictureDropPosition(globalPosition)?.paragraph;

  /// Character position under a file drop, scoped to the editable body.
  ({WmlParagraph paragraph, int offset})? pictureDropPosition(
    Offset globalPosition,
  ) {
    final (pageIndex, local) = _hitPage(globalToLocal(globalPosition));
    if (pageIndex < 0 || pageIndex >= laidOut.pages.length) return null;
    final page = laidOut.pages[pageIndex];
    if (local.dx < 0 ||
        local.dx > page.width ||
        local.dy < 0 ||
        local.dy > page.height ||
        page.headerBand.contains(local.dx, local.dy) ||
        page.footerBand.contains(local.dx, local.dy)) {
      return null;
    }
    _fitPageAt(pageIndex);
    final line = _lineAt(page, local);
    if (line?.sourceParagraph case final paragraph?) {
      if (line!.paragraphIndex < 0) return null;
      return (paragraph: paragraph, offset: _hitOffsetOnLine(line, local));
    }
    final paragraph = document.sections[page.sectionIndex].blocks
        .whereType<WmlParagraph>()
        .firstOrNull;
    return paragraph == null
        ? null
        : (paragraph: paragraph, offset: paragraph.text.length);
  }

  LaidOutLine? _lineAt(LaidOutPage page, Offset local) {
    final LaidOutBox? cell = _cellAt(page, local);
    LaidOutLine? best;
    var bestScore = double.infinity;
    for (final LaidOutLine line in page.lines) {
      if (cell != null && !_lineInCell(line, cell)) {
        continue;
      }
      final bool inY = local.dy >= line.y && local.dy <= line.y + line.height;
      if (!inY && cell == null) {
        continue;
      }
      final double lineW = line.width < 8 ? 8 : line.width;
      if (inY && local.dx >= line.x && local.dx <= line.x + lineW) {
        return line;
      }
      final double xDist = local.dx < line.x
          ? line.x - local.dx
          : (local.dx > line.x + lineW ? local.dx - (line.x + lineW) : 0);
      final double yDist = inY
          ? 0
          : (local.dy < line.y
                ? line.y - local.dy
                : local.dy - (line.y + line.height));
      final double score = yDist * 10000 + xDist;
      if (score < bestScore) {
        bestScore = score;
        best = line;
      }
    }
    if (best != null) {
      return best;
    }
    if (cell != null) {
      return null;
    }
    if (page.lines.isEmpty) return null;
    return local.dy < page.lines.first.y ? page.lines.first : page.lines.last;
  }

  void _dragVisual(Offset delta) {
    final int? handle = _visualHandle;
    final OfficeVisual? visual = selectedVisual?.visual;
    if (handle == null || visual == null) {
      return;
    }
    final Offset pageDelta = Offset(
      delta.dx / _viewScale,
      delta.dy / _viewScale,
    );
    if (pictureCropMode && handle < 8) {
      _cropFromHandle(handle, pageDelta, visual);
      return;
    }
    if (handle == 9) {
      onPreviewVisualMove?.call(pageDelta.dx, pageDelta.dy);
      return;
    }
    if (handle == 8) {
      _rotateFromPointer(visual);
      return;
    }
    _resizeFromHandle(handle, pageDelta, visual);
  }

  void _rotateFromPointer(OfficeVisual visual) {
    final LaidOutBox? box = _selectedVisualBox();
    if (box == null) {
      return;
    }
    final Offset window = _hoverLocal ?? Offset.zero;
    final (int page, Offset local) = _hitPage(window);
    if (page < 0) {
      return;
    }
    final Offset center = Offset(box.x + box.width / 2, box.y + box.height / 2);
    final double deg =
        math.atan2(local.dx - center.dx, center.dy - local.dy) * 180 / math.pi;
    onPreviewVisualRotate?.call(deg);
  }

  bool _trySelectedVisualHandle(int page, Offset local) {
    if (!_arrangesObjects) {
      return false;
    }
    final LaidOutBox? selectedBox = _selectedVisualBoxOn(page);
    if (selectedBox == null) {
      return false;
    }
    final int? handle = TransformHandles(
      Rect.fromLTWH(
        selectedBox.x,
        selectedBox.y,
        selectedBox.width,
        selectedBox.height,
      ),
    ).hit(local, radius: 14, showRotate: !pictureCropMode);
    if (handle == null) {
      return false;
    }
    _visualHandle = handle;
    _draggingVisual = true;
    onBeginVisualTransform?.call();
    markNeedsPaint();
    onChanged?.call();
    return true;
  }

  void _resizeFromHandle(int handle, Offset d, OfficeVisual visual) {
    var width = visual.width;
    var height = visual.height;
    var shift = 0.0;
    switch (handle) {
      case 0:
        shift = d.dx;
        width -= d.dx;
        height -= d.dy;
      case 1:
        height -= d.dy;
      case 2:
        width += d.dx;
        height -= d.dy;
      case 3:
        width += d.dx;
      case 4:
        width += d.dx;
        height += d.dy;
      case 5:
        height += d.dy;
      case 6:
        shift = d.dx;
        width -= d.dx;
        height += d.dy;
      case 7:
        shift = d.dx;
        width -= d.dx;
    }
    onPreviewVisualResize?.call(width: width, height: height);
    if (shift != 0) {
      onPreviewVisualMove?.call(shift, 0);
    }
  }

  void _cropFromHandle(int handle, Offset d, OfficeVisual visual) {
    final LaidOutBox? box = _selectedVisualBox();
    if (box == null || box.width <= 1 || box.height <= 1) {
      return;
    }
    final double dl = d.dx / box.width;
    final double dt = d.dy / box.height;
    var left = visual.picture.cropLeft;
    var top = visual.picture.cropTop;
    var right = visual.picture.cropRight;
    var bottom = visual.picture.cropBottom;
    switch (handle) {
      case 0:
        left += dl;
        top += dt;
      case 1:
        top += dt;
      case 2:
        right -= dl;
        top += dt;
      case 3:
        right -= dl;
      case 4:
        right -= dl;
        bottom -= dt;
      case 5:
        bottom -= dt;
      case 6:
        left += dl;
        bottom -= dt;
      case 7:
        left += dl;
    }
    onPreviewVisualCrop?.call(
      left: left,
      top: top,
      right: right,
      bottom: bottom,
    );
  }

  LaidOutBox? _selectedVisualBox() {
    final WmlVisual? selected = selectedVisual;
    if (selected == null) {
      return null;
    }
    for (final LaidOutPage page in laidOut.pages) {
      for (final LaidOutBox box in page.frames) {
        if (box.visual != null && identical(box.visual, selected.visual)) {
          return box;
        }
      }
    }
    return null;
  }

  bool _selectEquationAt(Offset window) {
    final (int page, Offset local) = _hitPage(window);
    if (page < 0 || page >= laidOut.pages.length) {
      return false;
    }
    final LaidOutBox? equationBox = _equationAt(laidOut.pages[page], local);
    final WmlEquation? equation = equationBox?.equation;
    if (equation == null) {
      return false;
    }
    final LaidOutOmml? omml = equationBox!.omml;
    final Offset inside = Offset(
      local.dx - equationBox.x,
      local.dy - equationBox.y,
    );
    final int? slot = omml == null
        ? null
        : PaintEquation.hitSlot(omml, inside, root: equation.math.root);
    final int? caret = omml == null || slot == null
        ? null
        : PaintEquation.hitCaret(
            omml,
            inside,
            slotIndex: slot,
            root: equation.math.root,
          );
    onSelectEquation?.call(equation, slot, caret);
    markNeedsPaint();
    onChanged?.call();
    return true;
  }

  LaidOutBox? _equationAt(LaidOutPage page, Offset local) {
    for (final box in _pageCellIndex(page).pointer.equations) {
      if (local.dx >= box.x - 4 &&
          local.dx <= box.x + box.width + 4 &&
          local.dy >= box.y - 4 &&
          local.dy <= box.y + box.height + 4) {
        return box;
      }
    }
    return null;
  }

  LaidOutBox? _frameAt(LaidOutPage page, Offset local) {
    LaidOutBox? best;
    var bestArea = double.infinity;
    for (final box in _pageCellIndex(page).pointer.frames) {
      if (_boxContains(box, local)) {
        final double area = box.width * box.height;
        if (area < bestArea) {
          bestArea = area;
          best = box;
        }
      }
    }
    return best;
  }

  LaidOutBox? _selectedFrameBoxOn(int page) {
    final WmlFrame? selected = selectedFrame;
    if (selected == null || page < 0 || page >= laidOut.pages.length) {
      return null;
    }
    for (final LaidOutBox box in laidOut.pages[page].frames) {
      if (box.frame != null && identical(box.frame, selected)) {
        return box;
      }
    }
    return null;
  }

  bool _trySelectedFrameHandle(int page, Offset local) {
    if (!_arrangesObjects || editingFrame) {
      return false;
    }
    final LaidOutBox? selectedBox = _selectedFrameBoxOn(page);
    if (selectedBox == null) {
      return false;
    }
    final int? handle = TransformHandles(
      Rect.fromLTWH(
        selectedBox.x,
        selectedBox.y,
        selectedBox.width,
        selectedBox.height,
      ),
    ).hit(local, radius: 14, showRotate: false);
    if (handle == null) {
      return false;
    }
    _frameHandle = handle;
    _draggingFrame = true;
    onBeginFrameTransform?.call();
    markNeedsPaint();
    onChanged?.call();
    return true;
  }

  void _dragFrame(Offset delta) {
    final int? handle = _frameHandle;
    final WmlFrame? frame = selectedFrame;
    if (handle == null || frame == null) {
      return;
    }
    final Offset pageDelta = Offset(
      delta.dx / _viewScale,
      delta.dy / _viewScale,
    );
    if (handle == 9 || handle == 8) {
      onPreviewFrameMove?.call(pageDelta.dx, pageDelta.dy);
      return;
    }
    var width = frame.width;
    var height = frame.height;
    var shiftX = 0.0;
    var shiftY = 0.0;
    switch (handle) {
      case 0:
        shiftX = pageDelta.dx;
        shiftY = pageDelta.dy;
        width -= pageDelta.dx;
        height -= pageDelta.dy;
      case 1:
        shiftY = pageDelta.dy;
        height -= pageDelta.dy;
      case 2:
        shiftY = pageDelta.dy;
        width += pageDelta.dx;
        height -= pageDelta.dy;
      case 3:
        width += pageDelta.dx;
      case 4:
        width += pageDelta.dx;
        height += pageDelta.dy;
      case 5:
        height += pageDelta.dy;
      case 6:
        shiftX = pageDelta.dx;
        width -= pageDelta.dx;
        height += pageDelta.dy;
      case 7:
        shiftX = pageDelta.dx;
        width -= pageDelta.dx;
    }
    onPreviewFrameResize?.call(width: width, height: height);
    if (shiftX != 0 || shiftY != 0) {
      onPreviewFrameMove?.call(shiftX, shiftY);
    }
  }

  LaidOutBox? _visualAt(LaidOutPage page, Offset local) {
    LaidOutBox? best;
    var bestArea = double.infinity;
    for (final box in _pageCellIndex(page).pointer.visuals) {
      if (local.dx >= box.x &&
          local.dx <= box.x + box.width &&
          local.dy >= box.y &&
          local.dy <= box.y + box.height) {
        final double area = box.width * box.height;
        if (area < bestArea) {
          bestArea = area;
          best = box;
        }
      }
    }
    return best;
  }

  LaidOutLine? _proofingLineAt(LaidOutPage page, Offset local) {
    for (final line in page.notes) {
      if (local.dy >= line.y && local.dy <= line.y + line.height) return line;
    }
    return _lineAt(page, local);
  }

  void _handleReviewTap(Offset window, Offset globalPosition) {
    if (onReviewTap == null || !config.allowsSelection) return;
    final (pageIndex, local) = _hitPage(window);
    if (pageIndex < 0 || pageIndex >= laidOut.pages.length) return;
    final page = laidOut.pages[pageIndex];
    if (_visualAt(page, local) != null || _equationAt(page, local) != null) {
      return;
    }
    final line = !compact && page.headerBand.contains(local.dx, local.dy)
        ? _nearestChromeLine(page.header, local)
        : !compact && page.footerBand.contains(local.dx, local.dy)
        ? _nearestChromeLine(page.footer, local)
        : _proofingLineAt(page, local);
    if (line == null ||
        local.dx < line.x ||
        local.dx > line.x + line.width ||
        local.dy < line.y ||
        local.dy > line.y + line.height) {
      return;
    }
    final paragraph = line.sourceParagraph;
    if (paragraph == null) return;
    final offset = line.proofingOffsetAt(_hitOffsetOnLine(line, local));
    if (offset == null) return;
    final hasIssue =
        _proofingFor(paragraph)?.any(
          (finding) =>
              offset >= finding.start &&
              (finding.start == finding.end
                  ? offset == finding.end
                  : offset < finding.end),
        ) ??
        false;
    final hasRevision = document.revisions.any(
      (revision) =>
          revision.accepted == null &&
          identical(
            WordRevisions.resolveParagraph(document, revision),
            paragraph,
          ) &&
          offset >= revision.start &&
          offset < revision.end,
    );
    if (!hasIssue && !hasRevision) return;
    onReviewTap!(
      OfficeContextHit(
        kind: OfficeContextKind.document,
        globalPosition: globalPosition,
        paragraph: paragraph,
        proofingOffset: offset,
      ),
    );
  }

  void _handleContext(PointerDownEvent event) {
    if (_showRulers &&
        !compact &&
        event.localPosition.dy <= WordRuler.size &&
        event.localPosition.dx >= WordRuler.size) {
      onContextMenu?.call(
        OfficeContextHit(
          kind: OfficeContextKind.horizontalRuler,
          globalPosition: event.position,
        ),
      );
      return;
    }
    final (int pageHint, Offset localHint) = _hitPage(event.localPosition);
    final _TableGeom? handle = pageHint >= 0 && pageHint < laidOut.pages.length
        ? _tableHandleAt(laidOut.pages[pageHint], localHint)
        : null;
    final ValueChanged<OfficeContextHit>? callback = onContextMenu;
    if (callback == null) {
      return;
    }
    final (int page, Offset local) = _hitPage(event.localPosition);
    if (page < 0 || page >= laidOut.pages.length) {
      callback(
        OfficeContextHit(
          kind: compact
              ? OfficeContextKind.comment
              : OfficeContextKind.document,
          globalPosition: event.position,
          commentId: selectedCommentId,
        ),
      );
      return;
    }
    final LaidOutPage laidPage = laidOut.pages[page];
    _fitPage(laidPage);
    final LaidOutBox? visual = _visualAt(laidPage, local);
    final LaidOutBox? equation = _equationAt(laidPage, local);
    final LaidOutBox? cell = _cellAt(laidPage, local);
    final int? commentId = _commentIdAt(laidPage, local) ?? selectedCommentId;
    final WmlHyperlink? link = _linkAt(laidPage, local);
    final OfficeContextKind kind;
    if (handle != null) {
      kind = OfficeContextKind.tableHandle;
    } else if (visual != null) {
      kind = OfficeContextKind.picture;
    } else if (equation != null) {
      kind = OfficeContextKind.equation;
    } else if (cell != null) {
      kind = OfficeContextKind.table;
    } else if (commentId != null) {
      kind = OfficeContextKind.comment;
    } else if (link != null) {
      kind = OfficeContextKind.hyperlink;
    } else {
      kind = OfficeContextKind.document;
    }
    final LaidOutLine? textLine =
        visual == null && equation == null && handle == null
        ? !compact && laidPage.headerBand.contains(local.dx, local.dy)
              ? _nearestChromeLine(laidPage.header, local)
              : !compact && laidPage.footerBand.contains(local.dx, local.dy)
              ? _nearestChromeLine(laidPage.footer, local)
              : _proofingLineAt(laidPage, local)
        : null;
    callback(
      OfficeContextHit(
        kind: kind,
        paragraph: textLine?.sourceParagraph,
        proofingOffset: textLine?.proofingOffsetAt(
          _hitOffsetOnLine(textLine, local),
        ),
        globalPosition: event.position,
        table: handle?.table ?? cell?.table,
        tableRow: cell?.tableRow,
        tableCol: cell?.tableCol,
        visual: visual?.visual,
        commentId: commentId,
        link: link,
        equation: equation?.equation,
      ),
    );
  }

  bool _tryInsertHandle(Offset window) {
    if (compact || !config.allowsMutation) {
      return false;
    }
    final (int page, Offset local) = _hitPage(window);
    if (page < 0 || page >= laidOut.pages.length) {
      return false;
    }
    final _TableInsertHit? hit = _insertHitAt(laidOut.pages[page], local);
    if (hit == null) {
      return false;
    }
    if (hit.column) {
      onInsertTableColumnAt?.call(hit.table, hit.index);
    } else {
      onInsertTableRowAt?.call(hit.table, hit.index);
    }
    markNeedsPaint();
    onChanged?.call();
    return true;
  }

  _TableInsertHit? _insertHitAt(LaidOutPage page, Offset local) {
    if (compact || !config.allowsMutation) {
      return null;
    }
    for (final _TableGeom table in _tablesOn(page)) {
      final _TableInsertHit? hit = _nearestInsertHit(table, local);
      if (hit != null && hit.button.inflate(6).contains(local)) {
        return hit;
      }
    }
    return null;
  }

  _TableInsertHit? _insertHoverAt(LaidOutPage page, Offset local) {
    if (compact || !config.allowsMutation) {
      return null;
    }
    for (final _TableGeom table in _tablesOn(page)) {
      final _TableInsertHit? hit = _nearestInsertHit(table, local);
      if (hit != null) {
        return hit;
      }
    }
    return null;
  }

  bool _tryTableBand(Offset window) {
    if (compact || !config.allowsSelection) {
      return false;
    }
    final (int page, Offset local) = _hitPage(window);
    if (page < 0 || page >= laidOut.pages.length) {
      return false;
    }
    final _TableBandHit? hit = _tableBandAt(laidOut.pages[page], local);
    if (hit == null) {
      return false;
    }
    _tableBand = (
      table: hit.table,
      column: hit.column,
      anchor: hit.index,
      current: hit.index,
    );
    onSelectTableBand?.call(
      hit.table,
      column: hit.column,
      from: hit.index,
      to: hit.index,
    );
    markNeedsPaint();
    onChanged?.call();
    return true;
  }

  void _extendTableBand(Offset window) {
    final ({WmlTable table, bool column, int anchor, int current})? drag =
        _tableBand;
    if (drag == null) {
      return;
    }
    final (int page, Offset local) = _hitPage(window);
    if (page < 0 || page >= laidOut.pages.length) {
      return;
    }
    final sheet = laidOut.pages[page];
    if (!drag.column &&
        sheet.frames.any(
          (box) =>
              box.isRepeatedTableHeader &&
              identical(box.table, drag.table) &&
              local.dy >= box.y &&
              local.dy < box.y + box.height,
        )) {
      return;
    }
    for (final _TableGeom table in _tablesOn(sheet)) {
      if (!identical(table.table, drag.table)) {
        continue;
      }
      final int index = drag.column
          ? table.colIndexAt(local.dx, clamp: true)
          : table.rowIndexAt(local.dy, clamp: true);
      if (index < 0 || index == drag.current) {
        return;
      }
      _tableBand = (
        table: drag.table,
        column: drag.column,
        anchor: drag.anchor,
        current: index,
      );
      onSelectTableBand?.call(
        drag.table,
        column: drag.column,
        from: drag.anchor,
        to: index,
      );
      markNeedsPaint();
      onChanged?.call();
      return;
    }
  }

  _TableBandHit? _tableBandAt(LaidOutPage page, Offset local) {
    if (compact) {
      return null;
    }
    const double gutter = 22;
    const double insertSlop = 5;
    for (final _TableGeom table in _tablesOn(page)) {
      if (table.handleRect.inflate(4).contains(local)) {
        continue;
      }
      for (final _TableInsertHit hit in table.insertHits) {
        if (hit.button.inflate(3).contains(local)) {
          return null;
        }
      }
      if (local.dx >= table.bounds.left - gutter &&
          local.dx < table.bounds.left - 1 &&
          local.dy >= table.bounds.top &&
          local.dy <= table.bounds.bottom) {
        if (!_nearAxisBoundary(
          table,
          local.dy,
          column: false,
          slop: insertSlop,
        )) {
          final int row = table.rowIndexAt(local.dy);
          if (row >= 0) {
            return _TableBandHit(
              table: table.table,
              column: false,
              index: row,
              highlight: table.rowBand(row, row),
            );
          }
        }
      }
      if (local.dy >= table.bounds.top - gutter &&
          local.dy < table.bounds.top - 1 &&
          local.dx >= table.bounds.left &&
          local.dx <= table.bounds.right) {
        if (!_nearAxisBoundary(
          table,
          local.dx,
          column: true,
          slop: insertSlop,
        )) {
          final int col = table.colIndexAt(local.dx);
          if (col >= 0) {
            return _TableBandHit(
              table: table.table,
              column: true,
              index: col,
              highlight: table.colBand(col, col),
            );
          }
        }
      }
    }
    return null;
  }

  bool _nearAxisBoundary(
    _TableGeom table,
    double value, {
    required bool column,
    required double slop,
  }) {
    final int count = column ? table.colCount : table.rowCount;
    for (int i = 0; i <= count; i++) {
      final double edge = column ? table.colBoundary(i) : table.rowBoundary(i);
      if ((value - edge).abs() <= slop) {
        return true;
      }
    }
    return false;
  }

  _TableGeom? _tableHandleAt(LaidOutPage page, Offset local) {
    if (compact) {
      return null;
    }
    for (final _TableGeom table in _tablesOn(page)) {
      if (table.handleRect.inflate(8).contains(local)) {
        return table;
      }
    }
    return null;
  }

  bool _tryTableHandle(Offset window) {
    final (int page, Offset local) = _hitPage(window);
    if (page < 0 || page >= laidOut.pages.length) {
      return false;
    }
    final _TableGeom? handle = _tableHandleAt(laidOut.pages[page], local);
    if (handle == null) {
      return false;
    }
    onSelectTable?.call(handle.table);
    markNeedsPaint();
    onChanged?.call();
    return true;
  }

  _TableInsertHit? _nearestInsertHit(_TableGeom table, Offset local) {
    if (!table.bounds.inflate(28).contains(local)) {
      return null;
    }
    if (table.handleRect.inflate(2).contains(local)) {
      return null;
    }
    _TableInsertHit? best;
    var bestDist = 8.0;
    for (final _TableInsertHit hit in table.insertHits) {
      if (hit.button.inflate(4).contains(local)) {
        return hit;
      }
      final bool onAxis;
      final double dist;
      if (hit.column) {
        final bool inTopGutter =
            local.dy >= table.bounds.top - 26 &&
            local.dy <= table.bounds.top + 4;
        onAxis = inTopGutter && (local.dx - hit.axis).abs() <= 6;
        dist = (local.dx - hit.axis).abs();
      } else {
        final bool inLeftGutter =
            local.dx >= table.bounds.left - 26 &&
            local.dx <= table.bounds.left + 4;
        onAxis = inLeftGutter && (local.dy - hit.axis).abs() <= 6;
        dist = (local.dy - hit.axis).abs();
      }
      if (!onAxis) {
        continue;
      }
      if (dist < bestDist) {
        bestDist = dist;
        best = hit;
      }
    }
    return best;
  }

  List<_TableGeom> _tablesOn(LaidOutPage page) {
    final cached = _tableGeometry.remove(page);
    if (cached != null) {
      _tableGeometry[page] = cached;
      return cached;
    }
    final Map<WmlTable, _TableGeom> groups = <WmlTable, _TableGeom>{};
    for (final LaidOutBox box in page.frames) {
      if (box.kind != LaidOutBoxKind.tableCell || box.table == null) {
        continue;
      }
      final WmlTable table = box.table!;
      final _TableGeom geom = groups.putIfAbsent(
        table,
        () => _TableGeom(table),
      );
      geom.add(box);
    }
    if (_tableGeometry.length >= _maxTextPicturePages) {
      _tableGeometry.remove(_tableGeometry.keys.first);
    }
    return _tableGeometry[page] = groups.values.toList(growable: false);
  }

  void _paintSelectedTables(Canvas canvas, LaidOutPage page) {
    if (selectedTable == null) {
      return;
    }
    for (final _TableGeom table in _tablesOn(page)) {
      if (!identical(selectedTable, table.table)) {
        continue;
      }
      canvas.drawRect(
        table.bounds,
        Paint()
          ..color = _theme.selectionStroke
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
      _paintTableHandle(canvas, table);
    }
  }

  void _paintTableBandChrome(Canvas canvas, LaidOutPage page) {
    final ({WmlTable table, bool column, int anchor, int current})? drag =
        _tableBand;
    if (drag != null) {
      for (final _TableGeom table in _tablesOn(page)) {
        if (!identical(table.table, drag.table)) {
          continue;
        }
        _paintTableBand(
          canvas,
          drag.column
              ? table.colBand(drag.anchor, drag.current)
              : table.rowBand(drag.anchor, drag.current),
          active: true,
        );
      }
      return;
    }
    if (!config.allowsSelection || compact) {
      return;
    }
    final Offset? hover = _hoverLocal;
    if (hover == null) {
      return;
    }
    final (int hoverPage, Offset local) = _hitPage(hover);
    if (hoverPage < 0 ||
        hoverPage >= laidOut.pages.length ||
        !identical(laidOut.pages[hoverPage], page)) {
      return;
    }
    final _TableBandHit? band = _tableBandAt(page, local);
    if (band != null) {
      _paintTableBand(canvas, band.highlight, active: false);
    }
  }

  void _paintTableInsertHandles(Canvas canvas, LaidOutPage page) {
    if (compact || !config.allowsMutation) {
      return;
    }
    final Offset? hover = _hoverLocal;
    Offset? local;
    if (hover != null) {
      final (int hoverPage, Offset pageLocal) = _hitPage(hover);
      if (hoverPage >= 0 &&
          hoverPage < laidOut.pages.length &&
          identical(laidOut.pages[hoverPage], page)) {
        local = pageLocal;
      }
    }
    if (local == null) {
      return;
    }
    for (final _TableGeom table in _tablesOn(page)) {
      if (!table.bounds.inflate(32).contains(local)) {
        continue;
      }
      if (selectedTable == null || !identical(selectedTable, table.table)) {
        _paintTableHandle(canvas, table);
      }
      final _TableInsertHit? hot = _nearestInsertHit(table, local);
      if (hot == null) {
        continue;
      }
      _paintInsertGuide(canvas, hot);
      _paintPlusButton(canvas, hot.button, active: true);
    }
  }

  void _paintInsertGuide(Canvas canvas, _TableInsertHit hot) {
    canvas.drawLine(
      hot.lineStart,
      hot.lineEnd,
      Paint()
        ..color = const Color(0x662E75B6)
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawLine(
      hot.lineStart,
      hot.lineEnd,
      Paint()
        ..color = const Color(0xFF2E75B6)
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
  }

  void _paintTableBand(Canvas canvas, Rect highlight, {required bool active}) {
    canvas.drawRect(
      highlight,
      Paint()
        ..color = active ? const Color(0x552E75B6) : const Color(0x332E75B6),
    );
  }

  void _paintTableHandle(Canvas canvas, _TableGeom table) {
    final Rect handle = table.handleRect;
    final bool selected =
        selectedTable != null && identical(selectedTable, table.table);
    canvas.drawRRect(
      RRect.fromRectAndRadius(handle, const Radius.circular(2)),
      Paint()
        ..color = selected ? const Color(0xFF2E75B6) : const Color(0xFFFFFFFF),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(handle, const Radius.circular(2)),
      Paint()
        ..color = const Color(0xFF2E75B6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    final Paint dots = Paint()
      ..color = selected ? const Color(0xFFFFFFFF) : const Color(0xFF2E75B6);
    for (int r = 0; r < 2; r++) {
      for (int c = 0; c < 2; c++) {
        canvas.drawCircle(
          Offset(handle.left + 3.5 + c * 5, handle.top + 3.5 + r * 5),
          1.05,
          dots,
        );
      }
    }
  }

  void _paintPlusButton(Canvas canvas, Rect button, {required bool active}) {
    canvas.drawCircle(
      button.center,
      button.width / 2,
      Paint()
        ..color = active ? const Color(0xFF2E75B6) : const Color(0xFFFFFFFF),
    );
    canvas.drawCircle(
      button.center,
      button.width / 2,
      Paint()
        ..color = const Color(0xFF2E75B6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    final Paint plus = Paint()
      ..color = active ? const Color(0xFFFFFFFF) : const Color(0xFF2E75B6)
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(button.center.dx - 3.2, button.center.dy),
      Offset(button.center.dx + 3.2, button.center.dy),
      plus,
    );
    canvas.drawLine(
      Offset(button.center.dx, button.center.dy - 3.2),
      Offset(button.center.dx, button.center.dy + 3.2),
      plus,
    );
  }

  LaidOutBox? _cellAt(LaidOutPage page, Offset local) =>
      _pageCellIndex(page).pointer.cellAt(local.dx, local.dy);

  bool _lineInCell(LaidOutLine line, LaidOutBox cell) {
    if (cell.paragraphIndex != null) {
      final int start = cell.paragraphIndex!;
      final int end = cell.paragraphEnd ?? start;
      return line.paragraphIndex >= start && line.paragraphIndex <= end;
    }
    // A picture-only or empty cell owns no paragraph and cannot clip a
    // neighboring body line that happens to share its horizontal coordinate.
    return false;
  }

  LaidOutBox? _cellForLine(
    LaidOutPage page,
    LaidOutLine line, {
    WmlFrame? containingFrame,
  }) {
    if (page.frames.isEmpty) return null;
    return _pageCellIndex(
      page,
    ).smallestAt(line.paragraphIndex, containingFrame: containingFrame);
  }

  WordPageCellIndex _pageCellIndex(LaidOutPage page) {
    final cached = _pageCellIndices[page];
    if (cached != null) return cached;
    if (_pageCellIndices.length >= _maxTextPicturePages) {
      _pageCellIndices.remove(_pageCellIndices.keys.first);
    }
    return _pageCellIndices[page] = WordPageCellIndex(page.frames);
  }

  int _hitOffsetOnLine(LaidOutLine line, Offset local) {
    if (line.glyphs.isEmpty) {
      final String text = line.overlayText ?? '';
      if (text.isEmpty || line.width <= 0) {
        return line.emptyCaretOffset ?? 0;
      }
      final painter = _overlayPainter(line);
      final page = line.pageIndex >= 0 && line.pageIndex < laidOut.pages.length
          ? laidOut.pages[line.pageIndex]
          : null;
      final x = _overlayOrigin(
        line,
        painter,
        pageWidth: page?.width,
        marginRight: page == null ? null : _marginRightOf(page),
      );
      final offset = painter
          .getPositionForOffset(
            Offset(local.dx - x, local.dy - _overlayY(line, painter)),
          )
          .offset;
      return offset.clamp(0, text.length);
    }
    return PaintRunText.hitLogicalIndexOnLine(
      line,
      local.dx,
      paragraph:
          line.sourceText ??
          line.sourceParagraph?.text ??
          _paragraphTextAt(line.paragraphIndex, line: line),
      themeFamily: _theme.fontFamily,
    );
  }

  void _resetPaintFit() {
    if (identical(_fittedLayout, laidOut)) {
      return;
    }
    _fittedLayout = laidOut;
    _fittedPages.clear();
    _proofingLines.clear();
  }

  void _fitPageAt(int pageIndex) {
    if (pageIndex < 0 || pageIndex >= laidOut.pages.length) {
      return;
    }
    _fitPage(laidOut.pages[pageIndex]);
  }

  static const _reuseLayoutTextPainters = bool.fromEnvironment(
    'QUDS_WORD_REUSE_LAYOUT_PAINTERS',
    defaultValue: true,
  );

  void _fitPage(LaidOutPage page) {
    if (laidOut.isPreview) return;
    _resetPaintFit();
    if (!_fittedPages.add(page)) {
      return;
    }
    void fit(LaidOutLine line) {
      PaintRunText.fitLine(
        line,
        line.sourceText ??
            line.sourceParagraph?.text ??
            _paragraphTextAt(line.paragraphIndex, line: line),
        themeFamily: _theme.fontFamily,
        reusePainterGeometry: true,
        reusePainter: !_reuseLayoutTextPainters
            ? null
            : (text, first) => _runPainterFor(
                text: text,
                first: first,
                ink: _documentInk(
                  line,
                  _colorFromHex(first.color),
                  glyph: first,
                ),
              ),
      );
    }

    for (final LaidOutLine line in page.lines) {
      fit(line);
    }
    for (final LaidOutLine line in page.header) {
      fit(line);
    }
    for (final LaidOutLine line in page.footer) {
      fit(line);
    }
    for (final LaidOutLine line in page.notes) {
      fit(line);
    }
  }

  @override
  /// describeSemanticsConfiguration API.
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isSemanticBoundary = true
      ..label = semanticsLabel
      ..value = semanticsValue
      ..isReadOnly = !this.config.allowsMutation
      ..isTextField = this.config.allowsMutation && selectedVisual == null
      ..textDirection = this.config.textDirection;
  }

  @override
  /// paint API.
  void paint(PaintingContext context, Offset offset) {
    _resetPaintFit();
    final zoteroRanges = _zoteroPaintIndex ??= _zoteroRangesForDocument();
    late final findHitsByParagraph = _findHitsInSelection();
    final Canvas canvas = context.canvas;
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = compact ? _theme.pageBackground : _theme.canvasBackground,
    );
    if (compact) {
      if (laidOut.pages.isNotEmpty) {
        _fitPage(laidOut.pages.first);
        _paintFrames(canvas, laidOut.pages.first);
        _paintSelectionBand(canvas, laidOut.pages.first);
        for (final LaidOutLine line in laidOut.pages.first.lines) {
          _paintZoteroFieldRanges(
            canvas,
            laidOut.pages.first,
            line,
            zoteroRanges[line.sourceParagraph],
          );
          if (findHits.isNotEmpty &&
              _paintsLineSelection(line, laidOut.pages.first)) {
            _paintFindHits(
              canvas,
              line,
              findHitsByParagraph[line.paragraphIndex],
            );
          }
          _drawLine(
            canvas,
            line,
            pageWidth: laidOut.pages.first.width,
            marginRight: _marginRightOf(laidOut.pages.first),
          );
          if (config.showFormattingMarks) {
            _paintFormattingMarks(canvas, laidOut.pages.first, line);
          }
          if (config.showsCaret &&
              hasFocus &&
              caret.visible &&
              line.paragraphIndex >= 0 &&
              line.paragraphIndex == caret.paragraphIndex &&
              caret.isOnLine(
                line,
                lastOfParagraph: _isLastParagraphLine(
                  laidOut.pages.first,
                  line,
                ),
              )) {
            _paintCaret(canvas, line);
          }
        }
      }
      if (hasFocus) {
        canvas.drawRect(
          Offset.zero & size,
          Paint()
            ..color = _theme.focusRing
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
      }
      canvas.restore();
      _images.endFrame();
      return;
    }

    final double scale = _viewScale;
    final double pageLeft = _pageLeftPx();
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(-viewport.origin.dx, -viewport.origin.dy);

    final viewBottom = viewport.origin.dy + size.height;
    final firstPage = laidOut.pageIndexAtContentY(viewport.origin.dy, scale);
    final centeredPage = laidOut.pageIndexAtContentY(
      viewport.origin.dy + size.height / 2,
      scale,
    );
    for (int i = firstPage; i < laidOut.pages.length; i++) {
      final double top = laidOut.pageStackTop(i, scale);
      if (top >= viewBottom) break;
      final LaidOutPage page = laidOut.pages[i];
      final Rect pageRect = Rect.fromLTWH(
        pageLeft,
        top,
        page.width * scale,
        page.height * scale,
      );
      if (!viewport.intersects(pageRect)) {
        continue;
      }
      _fitPage(page);
      _paintPageBackdrop(canvas, pageRect);

      canvas.save();
      canvas.translate(pageLeft, top);
      canvas.scale(scale);
      canvas.clipRect(Rect.fromLTWH(0, 0, page.width, page.height));
      // Use page-local coordinates and allow for antialiasing at the viewport
      // edge. Cached page text still records the whole page for later scrolls.
      final viewportInk = Rect.fromLTWH(
        (viewport.origin.dx - pageLeft) / scale,
        (viewport.origin.dy - top) / scale,
        size.width / scale,
        size.height / scale,
      ).inflate(2 / scale);
      final visibleInk =
          viewportInk.left <= 0 &&
              viewportInk.top <= 0 &&
              viewportInk.right >= page.width &&
              viewportInk.bottom >= page.height
          ? null
          : viewportInk;
      _paintPageDecorations(canvas, page, visibleInk);
      _paintSelectedTables(canvas, page);
      _paintTableBandChrome(canvas, page);
      if (_pageUsesHeaderFooterStory(page)) {
        // Put the editing background below the actual text and selection.
        _paintHeaderFooterChrome(canvas, page);
      }
      for (final LaidOutLine line in page.header) {
        _drawOverlay(
          canvas,
          line,
          pageWidth: page.width,
          marginRight: _marginRightOf(page),
        );
      }
      if (_editingHeaderFooter) {
        canvas.drawRect(
          Rect.fromLTWH(
            0,
            page.headerBand.height,
            page.width,
            page.height - page.headerBand.height - page.footerBand.height,
          ),
          Paint()..color = const Color(0x55F3F3F3),
        );
      }
      late final frameOwners = _frameOwners(page);
      if (!_editingHeaderFooter) {
        _paintSelectionBand(canvas, page);
        // Selection and proofing stay under the cached text layer. The text
        // layer itself is recorded once per page and reused for caret moves,
        // proofing updates and unrelated repaints.
        final searchOnPage = _searchMayPaintOn(page);
        final hasProofing =
            proofingLookup != null || proofingFindings.isNotEmpty;
        // A tall table can span many screens on one page. Process its visible
        // rows instead of recording proofing for the full page on a cold paint.
        final preferVisibleRows =
            visibleInk != null &&
            page.frames.isNotEmpty &&
            page.height > visibleInk.height * 3;
        if (hasProofing &&
            zoteroRanges.isEmpty &&
            !searchOnPage &&
            !preferVisibleRows) {
          _paintPageProofing(canvas, page);
        } else if (zoteroRanges.isNotEmpty || searchOnPage || hasProofing) {
          final lines = page.lines;
          final overlays = visibleInk == null || page.frames.isEmpty
              ? null
              : _pageCellIndex(page).overlayIndexFor(
                  lines.length,
                  (index) => _overlayCellClip(page, lines[index], frameOwners),
                );
          var endOfBatch = overlays == null ? lines.length : 0;
          for (var index = 0; index < lines.length; index++) {
            if (index == endOfBatch) {
              final batch = overlays!.nextBatch(index, visibleInk!);
              if (batch == null) break;
              index = batch.start;
              endOfBatch = batch.end;
            }
            final line = lines[index];
            final ranges = zoteroRanges[line.sourceParagraph];
            final findings = _proofingFor(line.sourceParagraph);
            final hasProofing = findings != null && findings.isNotEmpty;
            final lineHits = searchOnPage && _paintsLineSelection(line, page)
                ? findHitsByParagraph[line.paragraphIndex]
                : null;
            if (ranges == null && !hasProofing && lineHits == null) continue;
            final clip = page.frames.isEmpty
                ? null
                : _overlayCellClip(page, line, frameOwners);
            if (clip != null) {
              if (visibleInk != null && !visibleInk.overlaps(clip)) continue;
              canvas.save();
              canvas.clipRect(clip);
            }
            _paintZoteroFieldRanges(canvas, page, line, ranges);
            _paintFindHits(canvas, line, lineHits);
            if (findings != null && findings.isNotEmpty) {
              _paintLineProofing(canvas, page, line, findings);
            }
            if (clip != null) canvas.restore();
          }
        }
      }
      final pictures = _textPicturesForPage(page, centered: i == centeredPage);
      canvas.drawPicture(pictures.body);
      if (!_editingHeaderFooter &&
          config.showsCaret &&
          hasFocus &&
          caret.visible) {
        for (final line in _bodyCaretLinesOn(page)) {
          if (!caret.isOnLine(
            line,
            lastOfParagraph: _isLastParagraphLine(page, line),
          )) {
            continue;
          }
          final cell = _cellForLine(
            page,
            line,
            containingFrame: frameOwners[line.paragraphIndex],
          );
          if (cell != null) {
            canvas.save();
            canvas.clipRect(
              Rect.fromLTWH(cell.x, cell.y, cell.width, cell.height),
            );
          }
          _paintCaret(canvas, line, bodyParagraph: line.sourceParagraph);
          if (cell != null) canvas.restore();
        }
      }
      for (final LaidOutLine line in page.footer) {
        _drawOverlay(
          canvas,
          line,
          pageWidth: page.width,
          marginRight: _marginRightOf(page),
        );
      }
      _paintPageNotes(canvas, page, pictures, zoteroRanges);
      if (_pageUsesHeaderFooterStory(page)) {
        _paintHeaderFooterCaret(canvas, page);
      }
      canvas.restore();
      canvas.save();
      canvas.translate(pageLeft, top);
      canvas.scale(scale);
      _paintTableInsertHandles(canvas, page);
      _paintVisualHandles(canvas, page);
      canvas.restore();
    }
    canvas.restore();

    _paintScrollBar(canvas);
    _paintLinkHint(canvas);
    if (_showRulers) {
      final _RulerView ruler = _rulerView();
      WordRuler.paint(
        canvas,
        size,
        pageLeft: ruler.pageLeft,
        pageTop: ruler.pageTop,
        scale: ruler.scale,
        pageWidth: ruler.pageWidth,
        pageHeight: ruler.pageHeight,
        margins: ruler.margins,
        indent: ruler.indent,
        tabs: ruler.tabs,
        rtl: ruler.rtl,
        theme: _theme,
        unit: config.lengthUnit,
        defaultTabInterval: document.defaultTabStop ?? kDefaultTabWidth,
        hover: _rulerHover,
        active: _rulerDrag,
        readout: _rulerReadout,
        contentLeft: ruler.contentLeft,
        contentRight: ruler.contentRight,
        tickCache: _rulerTicks,
      );
    }
    if (hasFocus) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..color = _theme.focusRing
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
    canvas.restore();
    _images.endFrame();
  }

  ({WordTableCellRange range, Set<WmlTableCell> owners})? get _cellSelection {
    if (compact ||
        !config.allowsSelection ||
        _editingHeaderFooter ||
        selectedTable != null ||
        selectedTableBand != null ||
        caret.selectionAnchorParagraph == caret.paragraphIndex) {
      return null;
    }
    final key = (
      caret.selectionAnchorParagraph,
      caret.selectionAnchor,
      caret.paragraphIndex,
      caret.logicalIndex,
    );
    if (key == _cellSelectionKey) return _cachedCellSelection;

    final range = caret.tableCellRange(
      document,
      _bodyParagraphsForPaint,
      spanningOnly: true,
    );
    _cellSelectionKey = key;
    if (range == null) return _cachedCellSelection = null;
    final owners = WordTable.cellsInGridRect(
      range.table,
      range.r0,
      range.g0,
      range.r1,
      range.g1,
    ).toSet();
    return _cachedCellSelection = owners.isEmpty
        ? null
        : (range: range, owners: owners);
  }

  bool _cellSelected(LaidOutBox box) {
    // A selection in page chrome must not select body cells that happen to
    // have matching paragraph indices.
    if (_editingHeaderFooter) return false;
    if (selectedTable != null &&
        box.table != null &&
        identical(selectedTable, box.table)) {
      return true;
    }
    final ({WmlTable table, bool column, int from, int to})? band =
        selectedTableBand;
    if (band != null && box.table != null && identical(band.table, box.table)) {
      return _boxInTableBand(box, band);
    }
    if (_cellSelection case final selection?) {
      if (!identical(box.table, selection.range.table) ||
          box.isRepeatedTableHeader) {
        return false;
      }
      final rowIndex = box.tableRow;
      final columnIndex = box.tableCol;
      if (rowIndex == null || columnIndex == null) return false;
      final row = selection.range.table.rows.elementAtOrNull(rowIndex);
      final owner = row?.cells.elementAtOrNull(columnIndex);
      return owner != null && selection.owners.contains(owner);
    }
    return _selectionLeavesCell(box);
  }

  /// Word selects whole cells once a text selection reaches outside the
  /// cell it touches; a selection inside one cell stays ordinary text.
  bool _selectionLeavesCell(LaidOutBox box) {
    final int? start = box.paragraphIndex;
    if (start == null || caret.isCollapsed) {
      return false;
    }
    final int end = box.paragraphEnd ?? start;
    final int a = math.min(
      caret.selectionAnchorParagraph,
      caret.paragraphIndex,
    );
    final int b = math.max(
      caret.selectionAnchorParagraph,
      caret.paragraphIndex,
    );
    if (b < start || a > end) {
      return false;
    }
    return a < start || b > end;
  }

  bool _boxInTableBand(
    LaidOutBox box,
    ({WmlTable table, bool column, int from, int to}) band,
  ) {
    final int a = band.from < band.to ? band.from : band.to;
    final int b = band.from > band.to ? band.from : band.to;
    if (band.column) {
      final int col = box.tableGridCol ?? box.tableCol ?? 0;
      final int span = _cellGridSpan(box);
      return col <= b && col + span - 1 >= a;
    }
    final int row = box.tableRow ?? 0;
    return row >= a && row <= b;
  }

  int _cellGridSpan(LaidOutBox box) {
    final WmlTable? table = box.table;
    final int? rowIndex = box.tableRow;
    if (table == null || rowIndex == null || rowIndex >= table.rows.length) {
      return 1;
    }
    final int start = box.tableGridCol ?? box.tableCol ?? 0;
    var grid = table.rows[rowIndex].gridBefore;
    for (final WmlTableCell cell in table.rows[rowIndex].cells) {
      final int span = WordTable.spanOf(cell);
      if (grid == start) {
        return span;
      }
      grid += span;
    }
    return 1;
  }

  Rect? _overlayCellClip(
    LaidOutPage page,
    LaidOutLine line,
    Map<int, WmlFrame> frameOwners,
  ) {
    final cell = _cellForLine(
      page,
      line,
      containingFrame: frameOwners[line.paragraphIndex],
    );
    // Only clipped text has a reliable paint boundary. Unclipped glyphs can
    // extend beyond their laid-out line.
    return cell == null
        ? null
        : Rect.fromLTWH(cell.x, cell.y, cell.width, cell.height);
  }

  _LineProofingGeometry _proofingGeometryOn(LaidOutLine line) {
    final cached = _proofingLines[line];
    if (cached != null) return cached;
    if (_proofingLines.length >= _maxProofingLines) {
      _proofingLines.remove(_proofingLines.keys.first);
    }
    return _proofingLines[line] = _LineProofingGeometry(line);
  }

  void _paintPageBackdrop(Canvas canvas, Rect rect) {
    final key = (rect.size, _theme.pageBackground, _theme.pageBorder);
    var picture = _pageBackdrops[key];
    if (picture == null) {
      final recorder = ui.PictureRecorder();
      final recording = Canvas(recorder);
      final bounds = Offset.zero & rect.size;
      recording.drawShadow(
        Path()..addRect(bounds.inflate(1)),
        const Color(0x66000000),
        8,
        false,
      );
      recording.drawRect(bounds, Paint()..color = key.$2);
      recording.drawRect(
        bounds,
        Paint()
          ..color = key.$3
          ..style = PaintingStyle.stroke,
      );
      picture = recorder.endRecording();
      if (_pageBackdrops.length >= 8) {
        _pageBackdrops.remove(_pageBackdrops.keys.first)!.dispose();
      }
      _pageBackdrops[key] = picture;
    }
    canvas.save();
    canvas.translate(rect.left, rect.top);
    canvas.drawPicture(picture);
    canvas.restore();
  }

  void _paintPageProofing(Canvas canvas, LaidOutPage page) {
    _paintRecordedPageLayer(canvas, page, _pageProofingPictures, (recording) {
      late final owners = _frameOwners(page);
      for (final line in page.lines) {
        final findings = _proofingFor(line.sourceParagraph);
        if (findings == null || findings.isEmpty) continue;
        final clip = page.frames.isEmpty
            ? null
            : _overlayCellClip(page, line, owners);
        if (clip != null) {
          recording.save();
          recording.clipRect(clip);
        }
        _paintLineProofing(recording, page, line, findings);
        if (clip != null) recording.restore();
      }
    });
  }

  void _paintRecordedPageLayer(
    Canvas canvas,
    LaidOutPage page,
    Map<LaidOutPage, ui.Picture> cache,
    void Function(Canvas recording) paint,
  ) {
    if (cache[page] case final picture?) {
      canvas.drawPicture(picture);
      return;
    }
    final recorder = ui.PictureRecorder();
    paint(Canvas(recorder));
    final picture = recorder.endRecording();
    canvas.drawPicture(picture);
    if (picture.approximateBytesUsed > 1024 * 1024) {
      picture.dispose();
      return;
    }
    if (cache.length >= _maxTextPicturePages) {
      cache.remove(cache.keys.first)!.dispose();
    }
    cache[page] = picture;
  }

  void _paintLineProofing(
    Canvas canvas,
    LaidOutPage page,
    LaidOutLine line,
    List<OfficeProofingFinding> findings,
  ) {
    _paintProofing(canvas, line, findings: findings);
    if (line.overlayText?.isNotEmpty != true) return;
    final painter = _overlayPainter(line);
    final x = _overlayOrigin(
      line,
      painter,
      pageWidth: page.width,
      marginRight: _marginRightOf(page),
    );
    _paintProofingOverlay(canvas, line, painter, x, findings: findings);
  }

  void _paintFormattingMarks(
    Canvas canvas,
    LaidOutPage page,
    LaidOutLine line,
  ) {
    final paragraph = line.sourceParagraph;
    if (paragraph == null) return;
    final rtl = _paragraphRtl(
      line.paragraphIndex,
      line: line,
      sourceParagraph: paragraph,
    );
    final text = line.sourceText ?? paragraph.text;
    final ink = _theme.resolveDocumentColor(_theme.focusRing);
    TextPainter marker(String symbol) {
      final key = (symbol, ink, _theme.fontFamily);
      if (_formattingMarkPainters.length >= 24 &&
          !_formattingMarkPainters.containsKey(key)) {
        final oldest = _formattingMarkPainters.keys.first;
        _formattingMarkPainters.remove(oldest)!.dispose();
      }
      return _formattingMarkPainters.putIfAbsent(
        key,
        () => PaintRunText.plain(
          text: symbol,
          fontSize: 10,
          color: ink,
          themeFamily: _theme.fontFamily,
        )..layout(),
      );
    }

    void paintAt(String symbol, double x, {bool centered = false}) {
      final painter = marker(symbol);
      final left = centered
          ? x - painter.width / 2
          : rtl
          ? x - painter.width
          : x;
      painter.paint(
        canvas,
        Offset(left, line.y + (line.height - painter.height) / 2),
      );
    }

    for (final glyph in line.glyphs) {
      final symbol = switch (glyph.glyph.codePoint) {
        0x20 => '·',
        0x09 => rtl ? '←' : '→',
        0x0A => '↵',
        _ => null,
      };
      if (symbol != null && glyph.advance > 0) {
        paintAt(symbol, glyph.x + glyph.advance / 2, centered: true);
      }
    }
    final lastLine = _isLastParagraphLine(page, line);
    final span = CaretEngine.logicalSpan(line);
    final hardBreak =
        span.max < text.length && text.codeUnitAt(span.max) == 0x0A;
    if (!lastLine && !hardBreak) return;
    final x = line.glyphs.isEmpty
        ? line.x
        : PaintRunText.caretXOnLine(
            line,
            lastLine ? text.length : span.max,
            paragraph: text,
            themeFamily: _theme.fontFamily,
            paragraphRtl: rtl,
          );
    paintAt(lastLine ? '¶' : '↵', x);
  }

  void _paintProofing(
    Canvas canvas,
    LaidOutLine line, {
    List<OfficeProofingFinding>? findings,
  }) {
    findings ??= _proofingFor(line.sourceParagraph);
    if (findings == null || findings.isEmpty || line.glyphs.isEmpty) return;
    final geometry = bodyLayoutIsCurrent ? _proofingGeometryOn(line) : null;
    // For a handful of findings, a separate glyph scan is unlikely to pay off.
    final canCull = line.proofingOffsets == null && findings.length >= 4;
    late final span = geometry?.span ?? CaretEngine.logicalSpan(line);
    final candidates = !canCull
        ? findings
        : findings is WordProofingFindings
        ? geometry?.findingsFor(findings) ??
              findings.affecting(span.min, span.max)
        : findings.where(
            (mark) => WordProofingFindings.mayAffect(mark, span.min, span.max),
          );
    for (final finding in candidates) {
      for (final range in WordProofingGeometry.displayRanges(
        line,
        finding.start,
        finding.end,
      )) {
        final boxes = range.isCollapsed
            ? const <Rect>[]
            : geometry?.rectsFor(range) ??
                  _LineProofingGeometry.rectsOn(line, range);
        for (final box in boxes) {
          _proofingWave(
            canvas,
            box.left,
            box.right,
            box.bottom - 0.5,
            finding.category,
          );
        }
        if (range.isCollapsed &&
            (line.glyphs.any(
                  (glyph) => glyph.glyph.logicalIndex == range.start,
                ) ||
                (line.glyphs.any((glyph) => glyph.logicalEnd == range.start) &&
                    range.start ==
                        (line.sourceParagraph?.text.length ?? -1)))) {
          final x = PaintRunText.caretXOnLine(
            line,
            range.start,
            paragraph: line.sourceText ?? line.sourceParagraph?.text ?? '',
            themeFamily: _theme.fontFamily,
          );
          _proofingWave(
            canvas,
            x,
            x + 4,
            line.y + line.height - 0.5,
            finding.category,
          );
        }
      }
    }
  }

  void _paintProofingOverlay(
    Canvas canvas,
    LaidOutLine line,
    TextPainter painter,
    double x, {
    List<OfficeProofingFinding>? findings,
  }) {
    findings ??= _proofingFor(line.sourceParagraph);
    if (findings == null) return;
    final y = _overlayY(line, painter);
    for (final finding in findings) {
      for (final range in WordProofingGeometry.displayRanges(
        line,
        finding.start,
        finding.end,
      )) {
        if (range.start < 0 || range.end > (line.overlayText?.length ?? 0)) {
          continue;
        }
        if (range.isCollapsed) {
          final caret = painter.getOffsetForCaret(
            TextPosition(offset: range.start),
            Rect.zero,
          );
          _proofingWave(
            canvas,
            x + caret.dx,
            x + caret.dx + 4,
            y + painter.height,
            finding.category,
          );
        }
        for (final box in painter.getBoxesForSelection(
          TextSelection(baseOffset: range.start, extentOffset: range.end),
        )) {
          _proofingWave(
            canvas,
            x + box.left,
            x + box.right,
            y + box.bottom,
            finding.category,
          );
        }
      }
    }
  }

  void _proofingWave(
    Canvas canvas,
    double start,
    double end,
    double y,
    OfficeProofingCategory category,
  ) {
    if (end <= start) return;
    final key = (
      (start * 2).round(),
      (end * 2).round(),
      (y * 2).round(),
      category.index,
    );
    var path = _proofingPaths[key];
    if (path == null) {
      path = Path()..moveTo(start, y);
      var up = true;
      for (var x = start + 1.5; x < end; x += 1.5) {
        path.lineTo(x, y + (up ? -1 : 1));
        up = !up;
      }
      path.lineTo(end, y);
      if (_proofingPaths.length >= 2048) {
        _proofingPaths.remove(_proofingPaths.keys.first);
      }
      _proofingPaths[key] = path;
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..color = switch (category) {
          OfficeProofingCategory.spelling => const Color(0xFFD93025),
          OfficeProofingCategory.grammar => const Color(0xFF1967D2),
          OfficeProofingCategory.style => const Color(0xFF8E5B00),
        },
    );
  }

  bool _searchMayPaintOn(LaidOutPage page) {
    if (findHits.isEmpty || !config.allowsSelection || caret.isCollapsed) {
      return false;
    }
    if (!_pageParagraphRanges.containsKey(page)) {
      if (_pageParagraphRanges.length >= _maxTextPicturePages) {
        _pageParagraphRanges.remove(_pageParagraphRanges.keys.first);
      }
      int? first;
      int? last;
      // Body lines in tables and frames need not be in paragraph order.
      for (final line in page.lines) {
        final index = line.paragraphIndex;
        if (index < 0) continue;
        first = first == null ? index : math.min(first, index);
        last = last == null ? index : math.max(last, index);
      }
      _pageParagraphRanges[page] = first == null
          ? null
          : (first: first, last: last!);
    }
    final range = _pageParagraphRanges[page];
    if (range == null) return false;
    final selection = caret.normalizedRange;
    return range.first <= selection.endPara &&
        range.last >= selection.startPara;
  }

  Map<int, List<(int, OfficeFindHit)>> _findHitsInSelection() {
    final selection = caret.normalizedRange;
    final range = (selection.startPara, selection.endPara);
    final cached = _findHitsByParagraph;
    if (cached != null && _findHitParagraphRange == range) return cached;
    final hits = <int, List<(int, OfficeFindHit)>>{};
    for (var index = 0; index < findHits.length; index++) {
      final hit = findHits[index];
      final paragraph = hit.paragraphIndex;
      if (paragraph != null &&
          paragraph >= selection.startPara &&
          paragraph <= selection.endPara) {
        hits.putIfAbsent(paragraph, () => []).add((index, hit));
      }
    }
    _findHitParagraphRange = range;
    return _findHitsByParagraph = hits;
  }

  void _paintFindHits(
    Canvas canvas,
    LaidOutLine line,
    List<(int, OfficeFindHit)>? hits,
  ) {
    if (hits == null) return;
    late final span = CaretEngine.logicalSpan(line);
    for (final (index, hit) in hits) {
      // A discretionary hyphen at a match's exclusive end can still be
      // highlighted. Keep that boundary for the exact glyph geometry.
      if (line.glyphs.isNotEmpty &&
          (hit.end < span.min || hit.start >= span.max)) {
        continue;
      }
      final Color fill = index == activeFindIndex
          ? const Color(0x99F4B183)
          : const Color(0x66FFE699);
      for (final Rect r in CaretEngine.rangeRectsOnLine(
        line,
        line.y,
        line.height,
        hit.start,
        hit.end,
      )) {
        canvas.drawRect(r, Paint()..color = fill);
      }
    }
  }

  Map<WmlParagraph, List<WordZoteroFieldSelectionRange>>
  _zoteroRangesForDocument() {
    if (zoteroFieldRanges.isEmpty) return const {};
    final ranges =
        Map<WmlParagraph, List<WordZoteroFieldSelectionRange>>.identity();
    for (final range in zoteroFieldRanges) {
      if (range.start < 0 ||
          range.end <= range.start ||
          range.end > range.paragraph.text.length) {
        continue;
      }
      ranges.putIfAbsent(range.paragraph, () => []).add(range);
    }

    if (ranges.isEmpty) return const {};
    // Check attachment only for paragraphs the overlay actually references.
    // A stale range still requires checking all stories before it is dropped.
    final unattached = Set<WmlParagraph>.identity()..addAll(ranges.keys);
    void verify(Iterable<WmlParagraph> paragraphs) {
      if (unattached.isEmpty) return;
      for (final paragraph in paragraphs) {
        unattached.remove(paragraph);
        if (unattached.isEmpty) break;
      }
    }

    verify(document.paragraphs);
    for (final note in [...document.footnotes, ...document.endnotes]) {
      if (unattached.isEmpty) break;
      verify(note.allParagraphs);
    }
    for (final paragraph in unattached) {
      ranges.remove(paragraph);
    }
    return ranges;
  }

  void _paintZoteroFieldRanges(
    Canvas canvas,
    LaidOutPage page,
    LaidOutLine line,
    List<WordZoteroFieldSelectionRange>? ranges,
  ) {
    if (ranges == null || ranges.isEmpty) return;
    // Never infer ownership from a body index: note indexes are local and
    // incremental layout can reuse/renumber body lines after structural edits.
    final band = Path();
    TextPainter? painter;
    double? overlayX;
    if (line.glyphs.isEmpty && line.overlayText?.isNotEmpty == true) {
      painter = _overlayPainter(line);
      overlayX = _overlayOrigin(
        line,
        painter,
        pageWidth: page.width,
        marginRight: _marginRightOf(page),
      );
    }
    for (final range in ranges) {
      // Notes introduce display-only automatic labels. Project source offsets
      // before measuring, so highlighting never includes or shifts by a label.
      for (final display in WordProofingGeometry.displayRanges(
        line,
        range.start,
        range.end,
      )) {
        if (painter != null) {
          for (final box in painter.getBoxesForSelection(
            TextSelection(baseOffset: display.start, extentOffset: display.end),
          )) {
            band.addRect(
              box.toRect().shift(Offset(overlayX!, _overlayY(line, painter))),
            );
          }
        } else if (line.glyphs.isNotEmpty) {
          for (final rect in CaretEngine.rangeRectsOnLine(
            line,
            line.y,
            line.height,
            display.start,
            display.end,
          )) {
            band.addRect(rect);
          }
        }
      }
    }
    if (band.getBounds().isEmpty) return;
    canvas.save();
    final cell = line.paragraphIndex >= 0 ? _cellForLine(page, line) : null;
    if (cell != null) {
      canvas.clipRect(Rect.fromLTWH(cell.x, cell.y, cell.width, cell.height));
    } else if (line.paragraphIndex < 0 && line.boxWidth > 0) {
      // Note layout retains the exact content box even though its table
      // models are detached clones and cannot be matched by body indexes.
      canvas.clipRect(
        Rect.fromLTWH(line.boxX, line.y, line.boxWidth, line.height),
      );
    }
    canvas.drawPath(band, Paint()..color = const Color(0x667E57C2));
    canvas.restore();
  }

  /// Fill for selected text, cells and in-range pictures.
  Color get _textSelectionFill =>
      _theme.textSelectionFillFor(defaultTargetPlatform);

  /// Paints the whole page's text selection as one path, under the text.
  ///
  /// Like Word: one even band per line (the line's full box, so runs of
  /// different sizes do not make it ragged), no outline, paragraph spacing
  /// left out, the paragraph mark shown as a small block when the selection
  /// runs past a paragraph end. Drawing one path instead of a rect per line
  /// keeps the translucent fill from darkening where neighbours touch.
  void _paintSelectionBand(Canvas canvas, LaidOutPage page) {
    if (!config.allowsSelection ||
        caret.isCollapsed ||
        _cellSelection != null) {
      return;
    }
    final key = (
      page,
      caret.selectionAnchorParagraph,
      caret.selectionAnchor,
      caret.paragraphIndex,
      caret.logicalIndex,
      // A table band suppresses that table's text fill without moving the caret.
      selectedTableBand?.table,
    );
    var band = _selectionPaths[key];
    if (band == null && !_selectionPaths.containsKey(key)) {
      late final bodyParagraphs = _bodyParagraphsForPaint;
      for (final LaidOutLine line in page.lines) {
        if (!_paintsLineSelection(line, page)) {
          continue;
        }
        for (final Rect r in caret.selectionRectsOnLine(
          line,
          line.y,
          line.height,
          paragraph: line.paragraphIndex,
          lastOfParagraph: identical(
            laidOut.lastBodyLine(line.paragraphIndex),
            line,
          ),
          rtl: _paragraphRtl(
            line.paragraphIndex,
            line: line,
            bodyParagraphs: () => bodyParagraphs,
          ),
        )) {
          (band ??= Path()).addRect(r);
        }
      }
      if (_selectionPaths.length >= 16) {
        _selectionPaths.remove(_selectionPaths.keys.first);
      }
      _selectionPaths[key] = band;
    }
    if (band == null) return;
    canvas.drawPath(
      band,
      Paint()
        ..color = _textSelectionFill
        ..style = PaintingStyle.fill,
    );
  }

  bool _paintsLineSelection(LaidOutLine line, LaidOutPage page) {
    if (!config.allowsSelection || line.paragraphIndex < 0) {
      return false;
    }
    if (!caret.coversParagraph(line.paragraphIndex)) {
      return false;
    }
    if (page.frames.isEmpty) return true;
    final bandTable = selectedTableBand?.table;
    return !_pageCellIndex(page).anyAt(
      line.paragraphIndex,
      (box) =>
          _selectionLeavesCell(box) ||
          (bandTable != null && identical(box.table, bandTable)),
    );
  }

  bool get _ctrlFollow =>
      HardwareKeyboard.instance.isControlPressed ||
      HardwareKeyboard.instance.isMetaPressed;

  String _commentHint(WmlComment comment) {
    final String body = comment.text.trim();
    final String preview = body.isEmpty
        ? comment.author
        : '${comment.author}: ${body.split('\n').first}';
    if (comment.resolved) {
      return '$preview  ✓';
    }
    return preview;
  }

  WordPageTextHitIndex _textHitsOn(LaidOutPage page) {
    final cached = _pageTextHitIndices[page];
    if (cached != null) return cached;
    if (_pageTextHitIndices.length >= _maxTextPicturePages) {
      _pageTextHitIndices.remove(_pageTextHitIndices.keys.first);
    }
    return _pageTextHitIndices[page] = WordPageTextHitIndex(page);
  }

  int? _commentIdAt(LaidOutPage page, Offset local) =>
      _textHitsOn(page).commentIdAt(local);

  WmlHyperlink? _linkAt(LaidOutPage page, Offset local) {
    final toc = _tocTargetAt(page, local);
    if (toc != null && toc >= 0) {
      final paragraph = document.paragraphs.skip(toc).firstOrNull;
      if (paragraph != null) {
        return WmlHyperlink(
          anchor: paragraph.properties.bookmarkName ?? paragraph.text.trim(),
        );
      }
    }
    return _textHitsOn(page).linkAt(local);
  }

  void _paintLinkHint(Canvas canvas) {
    final Offset? hover = _hoverLocal;
    if (hover == null) {
      return;
    }
    final (int page, Offset local) = _hitPage(hover);
    if (page < 0 || page >= laidOut.pages.length) {
      return;
    }
    final int? commentId = _commentIdAt(laidOut.pages[page], local);
    final WmlComment? comment = commentId == null
        ? null
        : WordComment.byId(document, commentId);
    final WmlHyperlink? link = _linkAt(laidOut.pages[page], local);
    if (comment == null && link == null) {
      return;
    }
    final String hint = comment != null
        ? _commentHint(comment)
        : (_ctrlFollow
              ? link!.displayTarget
              : '${config.strings.followLinkHint}\n${link!.displayTarget}');
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: hint,
        style: const TextStyle(
          fontSize: 11,
          color: Color(0xFF222222),
          height: 1.25,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 260);
    final double x = (hover.dx + 16).clamp(8, size.width - painter.width - 8);
    final double y = (hover.dy + 18).clamp(8, size.height - painter.height - 8);
    final Rect box = Rect.fromLTWH(
      x - 6,
      y - 4,
      painter.width + 12,
      painter.height + 8,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(4)),
      Paint()..color = const Color(0xFFF7F7F7),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(4)),
      Paint()
        ..color = const Color(0xFFB0B0B0)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
    painter.paint(canvas, Offset(x, y));
    painter.dispose();
  }

  int? _tocTargetAt(LaidOutPage page, Offset local) {
    for (final box in _pageCellIndex(page).pointer.tocEntriesInHitOrder) {
      if (_boxContains(box, local, pad: 3)) {
        return box.paragraphIndex;
      }
    }
    return null;
  }

  void _paintVisualHandles(Canvas canvas, LaidOutPage page) {
    final frame = selectedFrame;
    final picture = selectedVisual?.visual;
    if (frame == null && picture == null) return;
    // Preserve layout order when both objects are selected so overlapping
    // handles are drawn in the same order as the objects themselves.
    final boxes = frame == null
        ? _pageCellIndex(page).pointer.visuals
        : picture == null
        ? _pageCellIndex(page).pointer.frames
        : page.frames;
    for (final box in boxes) {
      if (box.kind == LaidOutBoxKind.frame &&
          box.frame != null &&
          identical(box.frame, frame)) {
        TransformHandles(
          Rect.fromLTWH(box.x, box.y, box.width, box.height),
        ).paint(
          canvas,
          strokeColor: _theme.focusRing,
          fillColor: _theme.pageBackground,
          showKnobs: !editingFrame && !wrapsToWindow,
          showRotate: false,
          knobSize: 9,
        );
        continue;
      }
      final OfficeVisual? visual = box.visual;
      if (visual == null || box.kind == LaidOutBoxKind.tableCell) {
        continue;
      }
      if (!identical(visual, picture)) {
        // In-range pictures are tinted in [_paintFrames], not handled.
        continue;
      }
      TransformHandles(
        Rect.fromLTWH(box.x, box.y, box.width, box.height),
      ).paint(
        canvas,
        strokeColor: pictureCropMode
            ? const Color(0xFFFF8C1A)
            : _theme.focusRing,
        fillColor: _theme.pageBackground,
        showKnobs: !wrapsToWindow,
        showRotate: !pictureCropMode && !wrapsToWindow,
        cropMode: pictureCropMode && visual.isPicture,
        knobSize: 9,
      );
    }
  }

  void _paintRevisionMarkup(
    Canvas canvas,
    LaidOutLine line,
    List<WmlRevision> revisions,
  ) {
    for (final revision in revisions) {
      for (final LaidOutGlyph glyph in line.glyphs) {
        final int at = glyph.glyph.logicalIndex;
        if (at < revision.start || at >= revision.end) {
          continue;
        }
        final double x = glyph.x;
        final double w = glyph.advance;
        canvas.drawRect(
          Rect.fromLTWH(x, line.y, w, line.height),
          Paint()
            ..color = revision.kind.isFormatting
                ? const Color(0x334A78CC)
                : revision.kind.isInsertion
                ? const Color(0x3327AE60)
                : const Color(0x33C0392B),
        );
        if (revision.kind.isFormatting) continue;
        if (revision.kind.isInsertion) {
          canvas.drawLine(
            Offset(x, line.y + line.height - 1),
            Offset(x + w, line.y + line.height - 1),
            Paint()
              ..color = const Color(0xFF1B7A3A)
              ..strokeWidth = 1.6,
          );
        } else {
          canvas.drawLine(
            Offset(x, line.y + line.height * 0.55),
            Offset(x + w, line.y + line.height * 0.55),
            Paint()
              ..color = const Color(0xFFC0392B)
              ..strokeWidth = 1.6,
          );
        }
      }
    }
  }

  void _paintPageDecorations(
    Canvas canvas,
    LaidOutPage page,
    Rect? visibleInk,
  ) {
    if (_pageDecorationPictures[page] case final picture?
        when caret.isCollapsed &&
            selectedTable == null &&
            selectedTableBand == null &&
            selectedFrame == null &&
            !_editingHeaderFooter) {
      canvas.drawPicture(picture);
      return;
    }
    if (page.frames.isEmpty && document.watermark.isEmpty) return;
    final staticDecorations =
        caret.isCollapsed &&
        selectedTable == null &&
        selectedTableBand == null &&
        selectedFrame == null &&
        !_editingHeaderFooter &&
        page.frames.length <= 512 &&
        !page.frames.any(
          (box) =>
              (box.visual != null && box.kind != LaidOutBoxKind.tableCell) ||
              box.kind == LaidOutBoxKind.equation,
        );
    if (staticDecorations) {
      _paintRecordedPageLayer(canvas, page, _pageDecorationPictures, (
        recording,
      ) {
        _paintWatermark(recording, page);
        _paintFrames(recording, page, paintHandles: false);
      });
    } else {
      _paintWatermark(canvas, page);
      _paintFrames(canvas, page, paintHandles: false, visibleInk: visibleInk);
    }
  }

  void _paintWatermark(Canvas canvas, LaidOutPage page) {
    final String text = document.watermark.trim();
    if (text.isEmpty) {
      return;
    }
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: const Color(0x33888888),
          fontSize: (page.width * 0.12).clamp(22.0, 64.0),
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: PaintRunText.looksRtl(text)
          ? TextDirection.rtl
          : TextDirection.ltr,
    )..layout();
    canvas.save();
    canvas.translate(page.width / 2, page.height / 2);
    canvas.rotate(-0.6);
    painter.paint(canvas, Offset(-painter.width / 2, -painter.height / 2));
    canvas.restore();
    painter.dispose();
  }

  void _paintFrames(
    Canvas canvas,
    LaidOutPage page, {
    bool paintHandles = true,
    Rect? visibleInk,
  }) {
    const cellBorderWidth = 0.6;
    final visibleCells = visibleInk?.inflate(cellBorderWidth / 2);
    final boxes = page.frames;
    final paintIndex = visibleCells == null || boxes.isEmpty
        ? null
        : _pageCellIndex(page).paintIndex;
    var endOfBatch = paintIndex == null ? boxes.length : 0;
    for (var index = 0; index < boxes.length; index++) {
      if (index == endOfBatch) {
        final batch = paintIndex!.nextBatch(index, visibleCells!);
        if (batch == null) break;
        index = batch.start;
        endOfBatch = batch.end;
      }
      final box = boxes[index];
      if (box.kind == LaidOutBoxKind.tocEntry) {
        continue;
      }
      if (box.kind == LaidOutBoxKind.paragraphShade) {
        final Rect shade = Rect.fromLTWH(box.x, box.y, box.width, box.height);
        if (box.fillColor != null && box.fillColor!.isNotEmpty) {
          canvas.drawRect(
            shade,
            Paint()..color = _colorFromHex(box.fillColor!),
          );
        }
        if (box.strokeColor.isNotEmpty) {
          canvas.drawRect(
            shade,
            Paint()
              ..color = _colorFromHex(box.strokeColor)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 0.8,
          );
        }
        continue;
      }
      if (box.kind == LaidOutBoxKind.lineNumber) {
        final TextPainter painter = TextPainter(
          text: TextSpan(
            text: '${box.paragraphIndex ?? ''}',
            style: const TextStyle(color: Color(0xFF888888), fontSize: 8),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        painter.paint(canvas, Offset(box.x, box.y));
        painter.dispose();
        continue;
      }
      if (box.kind == LaidOutBoxKind.footnote) {
        if (box.fillColor != null && box.fillColor!.isNotEmpty) {
          // Modeled separators are fill-only frames with exact geometry.
          // The conventional fallback still carries an outline for the
          // historic PDF path and retains its established editor thickness.
          final thickness = box.strokeColor.isEmpty ? box.height : 0.7;
          canvas.drawRect(
            Rect.fromLTWH(box.x, box.y, box.width, thickness),
            Paint()..color = _colorFromHex(box.fillColor!),
          );
        }
        continue;
      }
      final Rect rect = Rect.fromLTWH(box.x, box.y, box.width, box.height);
      if (box.kind == LaidOutBoxKind.frame ||
          box.kind == LaidOutBoxKind.columnSep) {
        if (box.fillColor != null && box.fillColor!.isNotEmpty) {
          final paint = Paint()..color = _colorFromHex(box.fillColor!);
          final dash = box.columnSeparatorDash;
          if (dash.isEmpty) {
            canvas.drawRect(rect, paint);
          } else {
            final ink = rect.intersect(canvas.getLocalClipBounds());
            if (!ink.isEmpty) {
              final path = Path();
              final period = dash.fold(0.0, (total, length) => total + length);
              // Floor to a whole cycle so clipping a scrolled page does not
              // shift the phase. One path keeps the paint submission bounded.
              var y =
                  rect.top + ((ink.top - rect.top) / period).floor() * period;
              while (y < ink.bottom) {
                for (var index = 0; index < dash.length; index += 2) {
                  final end = math.min(y + dash[index], ink.bottom);
                  if (end > y) {
                    path.addRect(Rect.fromLTRB(rect.left, y, rect.right, end));
                  }
                  y += dash[index] + dash[index + 1];
                }
              }
              canvas.drawPath(path, paint);
            }
          }
        }
        final bool frameSelected =
            box.frame != null && identical(box.frame, selectedFrame);
        if (box.strokeColor.isNotEmpty && box.strokeColor != '00000000') {
          if (box.frame != null) {
            PaintDrawingLine.rectangle(
              canvas,
              rect,
              _colorFromHex(box.strokeColor),
              box.frame!.lineStyle,
            );
          } else {
            canvas.drawRect(
              rect,
              Paint()
                ..color = _colorFromHex(box.strokeColor)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 0.7,
            );
          }
        }
        if (frameSelected) {
          canvas.drawRect(
            rect,
            Paint()
              ..color = _theme.focusRing
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.8,
          );
        }
        if (frameSelected && paintHandles && !editingFrame) {
          TransformHandles(rect).paint(
            canvas,
            strokeColor: _theme.focusRing,
            fillColor: _theme.pageBackground,
            showKnobs: !wrapsToWindow,
            showRotate: false,
            knobSize: 9,
          );
        }
        continue;
      }
      if (box.kind == LaidOutBoxKind.equation && box.omml != null) {
        final bool selected =
            selectedEquation != null &&
            identical(box.equation, selectedEquation);
        PaintEquation.paint(
          canvas,
          rect,
          box.omml!,
          focusedSlot: selected ? equationSlot : null,
          selected: selected,
          caretVisible: selected && hasFocus && caret.visible,
          caretIndex: equationCaret,
          root: box.equation?.math.root,
        );
        continue;
      }
      final OfficeVisual? visual = box.visual;
      if (visual != null && box.kind != LaidOutBoxKind.tableCell) {
        final bool selected =
            selectedVisual != null && identical(visual, selectedVisual!.visual);
        if (!selected &&
            visibleInk != null &&
            PaintOfficeVisual.pictureOutsideViewport(
              visual,
              rect,
              visibleInk,
            )) {
          continue;
        }
        PaintOfficeVisual.paint(
          canvas,
          rect,
          visual,
          fontFamily: _theme.fontFamily ?? PaintRunText.fontFallbacks.first,
          images: _images,
          onImageReady: super.markNeedsPaint,
          cropPreview: pictureCropMode && visual.isPicture && selected,
        );
        if (!selected &&
            config.allowsSelection &&
            (isVisualInSelection?.call(visual) ?? false)) {
          // A picture inside a text selection is tinted like the text
          // around it; handles belong to a picture selected on its own.
          canvas.drawRect(rect, Paint()..color = _textSelectionFill);
        }
        if (paintHandles) {
          if (selected) {
            TransformHandles(rect).paint(
              canvas,
              strokeColor: pictureCropMode
                  ? const Color(0xFFFF8C1A)
                  : _theme.focusRing,
              fillColor: _theme.pageBackground,
              showKnobs: !wrapsToWindow,
              showRotate: !pictureCropMode && !wrapsToWindow,
              cropMode: pictureCropMode && visual.isPicture,
              knobSize: 9,
            );
          }
        }
        continue;
      }
      if (box.height <= 0.5) {
        continue;
      }
      if (box.kind == LaidOutBoxKind.tableCell &&
          visibleCells != null &&
          !visibleCells.overlaps(rect)) {
        continue;
      }
      if (box.fillColor != null) {
        canvas.drawRect(rect, Paint()..color = _colorFromHex(box.fillColor!));
      }
      if (config.allowsSelection && _cellSelected(box)) {
        canvas.drawRect(rect, Paint()..color = _textSelectionFill);
      }
      final border = Paint()..style = PaintingStyle.stroke;
      if (box.cellBorders.isEmpty &&
          box.strokePattern == 'single' &&
          box.strokeTop &&
          box.strokeRight &&
          box.strokeBottom &&
          box.strokeLeft) {
        canvas.drawRect(
          rect,
          border
            ..color = _colorFromHex(box.strokeColor)
            ..strokeWidth = box.strokeWidth == 0.5
                ? cellBorderWidth
                : box.strokeWidth,
        );
        continue;
      }
      for (final segment in box.tableBorderSegments()) {
        canvas.drawLine(
          Offset(segment.x1, segment.y1),
          Offset(segment.x2, segment.y2),
          border
            ..color = _colorFromHex(segment.color)
            ..strokeWidth = segment.weight,
        );
      }
    }
  }

  void _paintHeaderFooterChrome(Canvas canvas, LaidOutPage page) {
    final LaidOutBand band = editingFooter ? page.footerBand : page.headerBand;
    final Rect rect = Rect.fromLTWH(
      band.left,
      band.top,
      band.width,
      math.max(band.height, 28),
    );
    canvas.drawRect(rect, Paint()..color = const Color(0xFFF7F9FC));
    canvas.drawRect(
      rect,
      Paint()
        ..color = const Color(0xFF2E75B6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    final Path dash = Path();
    const double step = 5;
    for (double x = rect.left; x < rect.right; x += step * 2) {
      dash
        ..moveTo(x, rect.top)
        ..lineTo(math.min(x + step, rect.right), rect.top)
        ..moveTo(x, rect.bottom)
        ..lineTo(math.min(x + step, rect.right), rect.bottom);
    }
    canvas.drawPath(
      dash,
      Paint()
        ..color = const Color(0xFF2E75B6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    final TextPainter label = TextPainter(
      text: TextSpan(
        text: editingFooter ? 'Footer' : 'Header',
        style: const TextStyle(
          fontSize: 9,
          color: Color(0xFF2E75B6),
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    label.paint(canvas, Offset(band.left + 8, band.top + 4));
    label.dispose();
  }

  void _paintHeaderFooterCaret(Canvas canvas, LaidOutPage page) {
    if (!config.showsCaret || !hasFocus || !caret.visible) return;
    final story = editingFooter ? page.footer : page.header;
    for (final line in story) {
      if (_isActiveHeaderFooterLine(line) &&
          _caretIsOnLine(line, lastOfParagraph: identical(line, story.last))) {
        _paintCaret(canvas, line);
      }
    }
  }

  double _marginRightOf(LaidOutPage page) {
    if (page.sectionIndex < 0 ||
        page.sectionIndex >= document.sections.length) {
      return 72;
    }
    return document.sections[page.sectionIndex].margins.right;
  }

  TextPainter _overlayPainter(LaidOutLine line) {
    final text = line.overlayText ?? '';
    final paragraph = line.sourceParagraph;
    final run = line.overlayBaseline != null && paragraph != null
        ? WmlRunEdit.propsAt(paragraph, 0)
        : null;
    final family = run == null || text.isEmpty
        ? null
        : OfficeTypeface.familyForRun(run, text.runes.first);
    return _textPainterFor((
      overlay: true,
      text: text,
      family: family,
      fontSize: line.overlaySize,
      bold: line.overlayBold,
      italic: run?.italic == true,
      kerning: true,
      bidiLevel: 0,
      underline: line.hyperlink == null
          ? WmlUnderline.none
          : WmlUnderline.single,
      ink: _documentInk(
        line,
        line.hyperlink != null
            ? const Color(0xFF0563C1)
            : _colorFromHex(
                line.overlayColor == null || line.overlayColor!.isEmpty
                    ? '444444'
                    : line.overlayColor!,
              ),
      ),
      themeFamily: _theme.fontFamily,
    ));
  }

  TextPainter _createOverlayPainter(_TextPaintKey key) {
    assert(() {
      _overlayPainterBuildCount++;
      return true;
    }());
    return TextPainter(
      text: TextSpan(
        text: key.text,
        style: TextStyle(
          fontSize: key.fontSize,
          fontWeight: key.bold ? FontWeight.w700 : FontWeight.w400,
          fontFamily: PaintRunText.familyFor(
            text: key.text,
            runFamily: key.family,
            themeFamily: key.themeFamily,
          ),
          fontFamilyFallback: PaintRunText.fallbacksFor(
            key.text,
            runFamily: key.family,
          ),
          fontStyle: key.italic ? FontStyle.italic : FontStyle.normal,
          color: key.ink,
          decoration: key.underline == WmlUnderline.none
              ? TextDecoration.none
              : TextDecoration.underline,
          height: 1.0,
        ),
      ),
      textDirection: PaintRunText.directionFor(
        bidiLevel: key.bidiLevel,
        text: key.text,
      ),
      maxLines: 1,
    );
  }

  static double _overlayY(LaidOutLine line, TextPainter painter) {
    final baseline = line.overlayBaseline;
    if (baseline == null) return line.y;
    return line.y +
        baseline -
        painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
  }

  double _overlayOrigin(
    LaidOutLine line,
    TextPainter painter, {
    double? pageWidth,
    double? marginRight,
  }) {
    var x = line.x;
    if (line.tocLeader) {
      x = line.boxWidth > 0
          ? line.boxX + line.boxWidth - painter.width
          : WordToc.pageNumberX(
              pageWidth: pageWidth ?? laidOut.pageSize.width,
              marginRight: marginRight ?? 72,
              numberWidth: painter.width,
            );
    } else if (line.justification == WmlJustification.right) {
      final double rightEdge = line.width > 1
          ? line.x + line.width
          : (pageWidth ?? laidOut.pageSize.width);
      x = rightEdge - painter.width;
    } else if (line.justification == WmlJustification.center) {
      x = line.x + (line.width - painter.width) / 2;
    }
    return x;
  }

  void _drawOverlay(
    Canvas canvas,
    LaidOutLine line, {
    double? pageWidth,
    double? marginRight,
    bool paintProofing = true,
  }) {
    if (line.overlayText == null || line.overlayText!.isEmpty) return;
    final painter = _overlayPainter(line);
    final x = _overlayOrigin(
      line,
      painter,
      pageWidth: pageWidth,
      marginRight: marginRight,
    );
    final y = _overlayY(line, painter);
    if (_isActiveHeaderFooterLine(line) &&
        config.allowsSelection &&
        !caret.isCollapsed &&
        caret.coversParagraph(line.paragraphIndex)) {
      final selection = caret.normalizedRange;
      final start = line.paragraphIndex == selection.startPara
          ? selection.startIdx
          : 0;
      final end = line.paragraphIndex == selection.endPara
          ? selection.endIdx
          : (line.sourceParagraph?.text.length ?? 0);
      for (final range in WordProofingGeometry.displayRanges(
        line,
        start,
        end,
      )) {
        for (final box in painter.getBoxesForSelection(
          TextSelection(baseOffset: range.start, extentOffset: range.end),
        )) {
          canvas.drawRect(
            box.toRect().shift(Offset(x, y)),
            Paint()..color = _textSelectionFill,
          );
        }
      }
    }
    painter.paint(canvas, Offset(x, y));
    if (paintProofing) _paintProofingOverlay(canvas, line, painter, x);
  }

  Map<WmlParagraph, int> _paragraphIndices() {
    if (identical(_paragraphIndicesFor, document) &&
        _paragraphIndicesCache != null) {
      return _paragraphIndicesCache!;
    }
    final paragraphs = _bodyParagraphsForPaint;
    _paragraphIndicesFor = document;
    return _paragraphIndicesCache = <WmlParagraph, int>{
      for (var index = 0; index < paragraphs.length; index++)
        paragraphs[index]: index,
    };
  }

  Map<int, WmlFrame> _frameOwners(LaidOutPage page) {
    final cached = _frameOwnersCache[page];
    if (cached != null) return cached;
    final owners = <int, WmlFrame>{};
    late final paragraphIndices = _paragraphIndices();
    for (final box in page.frames) {
      final frame = box.frame;
      if (frame == null) continue;
      for (final paragraph in WordTree.paragraphs(frame.blocks)) {
        final index = paragraphIndices[paragraph];
        if (index != null) owners[index] = frame;
      }
    }
    _frameOwnersCache[page] = owners;
    return owners;
  }

  _PageTextInkState _pageTextInkState(LaidOutPage page) {
    if (!_theme.adaptDocumentColors) {
      return (selectedCommentId: selectedCommentId, adaptive: null);
    }
    final selectsCells = config.allowsSelection && !_editingHeaderFooter;
    final band = selectsCells ? selectedTableBand : null;
    final rectangle = _cellSelection?.range;
    final anchor = caret.selectionAnchorParagraph;
    final current = caret.paragraphIndex;
    return (
      selectedCommentId: selectedCommentId,
      adaptive: (
        selectedTable: selectsCells ? selectedTable : null,
        selectedTableBand: band == null
            ? null
            : (
                table: band.table,
                column: band.column,
                from: math.min(band.from, band.to),
                to: math.max(band.from, band.to),
              ),
        // Only a cross-paragraph selection can select a whole cell. Offsets,
        // ordinary caret movement, and blinking leave recorded ink unchanged.
        rectangularSelection: rectangle,
        spanningSelection:
            rectangle == null &&
                selectsCells &&
                !caret.isCollapsed &&
                anchor != current
            ? (from: math.min(anchor, current), to: math.max(anchor, current))
            : null,
        selectionFill: _textSelectionFill,
        editingHeader: editingHeader,
        editingFooter: editingFooter,
        pageUsesActiveStory: _pageUsesHeaderFooterStory(page),
      ),
    );
  }

  _CachedPageText _textPicturesForPage(
    LaidOutPage page, {
    required bool centered,
  }) {
    final inkState = _pageTextInkState(page);
    final cached = _textPictures.remove(page);
    if (cached != null) {
      if (cached.inkState == inkState) {
        cached.wasCentered |= centered;
        _textPictures[page] = cached;
        return cached;
      }
      _textPictureBytes -= cached.approximateBytesUsed;
      cached.dispose();
    }
    final frameOwners = _frameOwners(page);
    final hasRevisions = document.revisions.isNotEmpty;
    late final revisions = _bodyRevisionPaintIndex ??=
        WordRevisions.bodyRevisionsByParagraph(document);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.clipRect(Rect.fromLTWH(0, 0, page.width, page.height));
    for (final LaidOutLine line in page.lines) {
      final LaidOutBox? cell = _cellForLine(
        page,
        line,
        containingFrame: frameOwners[line.paragraphIndex],
      );
      if (cell != null) {
        canvas.save();
        canvas.clipRect(Rect.fromLTWH(cell.x, cell.y, cell.width, cell.height));
      }
      if (hasRevisions && line.glyphs.isNotEmpty && line.paragraphIndex >= 0) {
        if (revisions[line.paragraphIndex] case final changes?) {
          _paintRevisionMarkup(canvas, line, changes);
        }
      }
      _drawLine(
        canvas,
        line,
        pageWidth: page.width,
        marginRight: _marginRightOf(page),
        paintProofing: false,
      );
      if (config.showFormattingMarks) _paintFormattingMarks(canvas, page, line);
      if (cell != null) canvas.restore();
    }
    final pictures = _CachedPageText(
      inkState,
      recorder.endRecording(),
      wasCentered: centered || (cached?.wasCentered ?? false),
    );
    _textPictures[page] = pictures;
    _textPictureBytes += pictures.approximateBytesUsed;
    _evictTextPictures(keep: page);
    return pictures;
  }

  void _paintPageNotes(
    Canvas canvas,
    LaidOutPage page,
    _CachedPageText pictures,
    Map<WmlParagraph, List<WordZoteroFieldSelectionRange>> zoteroRanges,
  ) {
    if (page.notes.isEmpty) return;
    final hasAnnotations =
        _editingHeaderFooter ||
        page.notes.any(
          (line) =>
              zoteroRanges.containsKey(line.sourceParagraph) ||
              _proofingFor(line.sourceParagraph)?.isNotEmpty == true,
        );
    if (hasAnnotations) {
      // A note's background and proofing ink must stay next to its own
      // glyphs in paint order, including in overlapping cells and frames.
      for (final line in page.notes) {
        _paintZoteroFieldRanges(
          canvas,
          page,
          line,
          zoteroRanges[line.sourceParagraph],
        );
        _drawLine(
          canvas,
          line,
          pageWidth: page.width,
          marginRight: _marginRightOf(page),
        );
      }
      return;
    }

    var notes = pictures.notes;
    if (notes == null) {
      final recorder = ui.PictureRecorder();
      final recording = Canvas(recorder);
      final marginRight = _marginRightOf(page);
      for (final line in page.notes) {
        _drawLine(
          recording,
          line,
          pageWidth: page.width,
          marginRight: marginRight,
          paintProofing: false,
        );
      }
      notes = pictures.notes = recorder.endRecording();
      _textPictureBytes += notes.approximateBytesUsed;
      _evictTextPictures(keep: page);
    }
    canvas.drawPicture(notes);
  }

  void _evictTextPictures({required LaidOutPage keep}) {
    while (_textPictures.length > 1 &&
        (_textPictures.length > _maxTextPicturePages ||
            _textPictureBytes > _maxTextPictureBytes)) {
      // A sliver of the next page may be visible during a jump. Keep pages
      // the reader actually centered until the peripheral pages age out.
      var oldest = _textPictures.keys.first;
      for (final entry in _textPictures.entries) {
        if (identical(entry.key, keep) || entry.value.wasCentered) continue;
        oldest = entry.key;
        break;
      }
      final evicted = _textPictures.remove(oldest)!;
      _textPictureBytes -= evicted.approximateBytesUsed;
      evicted.dispose();
      _frameOwnersCache.remove(oldest);
    }
  }

  void _drawLine(
    Canvas canvas,
    LaidOutLine line, {
    double? pageWidth,
    double? marginRight,
    bool paintProofing = true,
  }) {
    if (line.isParagraphStart &&
        line.listLabel != null &&
        line.listLabel!.isNotEmpty) {
      final first = line.glyphs.firstOrNull;
      final label = line.listLabel!.trimRight();
      final family = PaintRunText.familyFor(
        text: label,
        runFamily: first?.fontFamily,
        themeFamily: _theme.fontFamily,
      );
      final rgb = int.tryParse(first?.color ?? '', radix: 16);
      final marker = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyle(
            fontSize: first?.fontSize ?? 11,
            fontFamily: family,
            fontFamilyFallback: PaintRunText.fallbacksFor(
              label,
              runFamily: family,
            ),
            fontWeight: first?.bold == true
                ? FontWeight.bold
                : FontWeight.normal,
            fontStyle: first?.italic == true
                ? FontStyle.italic
                : FontStyle.normal,
            color: _documentInk(
              line,
              rgb == null ? const Color(0xFF222222) : Color(0xFF000000 | rgb),
            ),
            height: 1.0,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      );
      try {
        marker.layout();
        final baseline = marker.computeDistanceToActualBaseline(
          TextBaseline.alphabetic,
        );
        marker.paint(
          canvas,
          Offset(
            line.sourceParagraph?.properties.listLabelUsesSpace == true ||
                    line.listMarkerX == 0
                ? line.x - marker.width - (first?.fontSize ?? 11) * .25
                : line.listMarkerX,
            first == null ? line.y : first.y - baseline,
          ),
        );
      } finally {
        marker.dispose();
      }
    }
    if (line.glyphs.isEmpty) {
      _drawOverlay(
        canvas,
        line,
        pageWidth: pageWidth,
        marginRight: marginRight,
        paintProofing: paintProofing,
      );
      return;
    }
    if (paintProofing) _paintProofing(canvas, line);
    final String paragraph =
        line.sourceText ??
        line.sourceParagraph?.text ??
        _paragraphTextAt(line.paragraphIndex, line: line);
    final splitWords = PaintRunText.splitsWordsForPaint(line);
    var start = 0;
    while (start < line.glyphs.length) {
      final LaidOutGlyph first = line.glyphs[start];
      var end = start + 1;
      while (end < line.glyphs.length &&
          PaintRunText.samePaintRun(first, line.glyphs[end])) {
        end++;
      }
      if (first.commentIds.isNotEmpty) {
        final double x0 = first.x;
        final last = line.glyphs[end - 1];
        final double x1 = last.x + last.advance;
        final bool active =
            selectedCommentId != null &&
            first.commentIds.contains(selectedCommentId);
        canvas.drawRect(
          Rect.fromLTWH(x0, line.y, x1 - x0, line.height),
          Paint()
            ..color = Color(
              active ? 0xFFF4B183 : 0xFFFFF2CC,
            ).withValues(alpha: 0.88),
        );
      }
      if (first.highlight != null) {
        final double x0 = first.x;
        final last = line.glyphs[end - 1];
        final double x1 = last.x + last.advance;
        canvas.drawRect(
          Rect.fromLTWH(x0, line.y, x1 - x0, line.height),
          Paint()..color = _colorFromHex(first.highlight!),
        );
      }
      if (splitWords) {
        var i = start;
        while (i < end) {
          if (line.glyphs[i].glyph.isSpace) {
            i++;
            continue;
          }
          var j = i + 1;
          while (j < end && !line.glyphs[j].glyph.isSpace) {
            j++;
          }
          _paintTextRun(canvas, line, paragraph, line.glyphs.sublist(i, j));
          i = j;
        }
      } else {
        _paintTextRun(canvas, line, paragraph, line.glyphs.sublist(start, end));
      }
      start = end;
    }
    if (line.overlayText != null && line.overlayText!.isNotEmpty) {
      _drawTocLeader(
        canvas,
        line,
        pageWidth: pageWidth,
        marginRight: marginRight,
      );
      _drawOverlay(
        canvas,
        line,
        pageWidth: pageWidth,
        marginRight: marginRight,
        paintProofing: paintProofing,
      );
    }
  }

  void _paintTextRun(
    Canvas canvas,
    LaidOutLine line,
    String paragraph,
    List<LaidOutGlyph> run,
  ) {
    if (run.isEmpty) {
      return;
    }
    final LaidOutGlyph first = run.first;
    final String text = PaintRunText.runText(paragraph, run);
    if (text.isEmpty) {
      return;
    }
    final Color ink = _documentInk(
      line,
      _colorFromHex(first.color),
      glyph: first,
    );
    final TextPainter painter = _runPainterFor(
      text: text,
      first: first,
      ink: ink,
    );
    final double paintX = PaintRunText.runPaintOrigin(
      run,
      painter,
      text,
      paragraph,
      horizontalScale: line.horizontalScale,
    );
    // Layout already positions the baseline, including mixed-size runs,
    // inline pictures and superscripts. TextPainter's top is not that
    // baseline: height:1 redistributes leading differently for each face.
    // Align to the model baseline instead of hanging every face from y.
    final top =
        first.y -
        painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    final scaled = line.horizontalScale != 1;
    if (scaled) {
      canvas.save();
      canvas.translate(paintX, top);
      canvas.scale(line.horizontalScale, 1);
    }
    final offset = scaled ? Offset.zero : Offset(paintX, top);
    if (first.underline == WmlUnderline.single ||
        first.underline == WmlUnderline.thick) {
      PaintRunText.paintUnderlined(
        canvas,
        offset,
        decorated: painter,
        text: text,
        first: first,
        themeFamily: _theme.fontFamily,
        color: ink,
      );
    } else {
      painter.paint(canvas, offset);
    }
    if (scaled) canvas.restore();
  }

  TextPainter _runPainterFor({
    required String text,
    required LaidOutGlyph first,
    required Color ink,
  }) {
    return _textPainterFor((
      overlay: false,
      text: text,
      family: first.fontFamily,
      fontSize: first.fontSize,
      bold: first.bold,
      italic: first.italic,
      kerning: first.kerning,
      bidiLevel: first.glyph.level,
      underline: first.underline,
      ink: ink,
      themeFamily: _theme.fontFamily,
    ), first: first);
  }

  TextPainter _textPainterFor(_TextPaintKey key, {LaidOutGlyph? first}) {
    final cached =
        _reusedTextPainters.remove(key) ?? _newTextPainters.remove(key);
    if (cached != null) {
      _reusedTextPainters[key] = cached;
      if (_reusedTextPainters.length > _maxReusedTextPainters) {
        final oldest = _reusedTextPainters.keys.first;
        _newTextPainters[oldest] = _reusedTextPainters.remove(oldest)!;
      }
      return cached;
    }
    final painter =
        (first == null
              ? _createOverlayPainter(key)
              : PaintRunText.painterFor(
                  text: key.text,
                  first: first,
                  themeFamily: key.themeFamily,
                  color: key.ink,
                  decoration: key.underline == WmlUnderline.none
                      ? TextDecoration.none
                      : TextDecoration.underline,
                  decorationStyle: underlineStyleFor(key.underline),
                  decorationThickness: key.underline.isHeavy ? 2 : null,
                ))
          ..layout();
    if (_newTextPainters.length + _reusedTextPainters.length >=
        _maxTextPainters) {
      final oldest = _newTextPainters.keys.first;
      _newTextPainters.remove(oldest)!.dispose();
    }
    _newTextPainters[key] = painter;
    return painter;
  }

  Color _documentInk(LaidOutLine line, Color authored, {LaidOutGlyph? glyph}) {
    if (!_theme.adaptDocumentColors ||
        line.pageIndex < 0 ||
        line.pageIndex >= laidOut.pages.length) {
      return authored;
    }
    final LaidOutPage page = laidOut.pages[line.pageIndex];
    final Offset point = Offset(
      glyph == null ? line.x + 1 : glyph.x + glyph.advance / 2,
      line.y + line.height / 2,
    );
    Color? background = _theme.pageBackground;
    // Follow the same painter order as _paintFrames: an outer cell/frame can
    // be covered by a nested paragraph shade or another filled container.
    // Pixels beneath pictures/charts are unknown; leave their overlay ink
    // authored instead of assuming they have the dark page's background.
    for (final LaidOutBox box in page.frames) {
      if (box.height <= 0.5 ||
          !Rect.fromLTWH(box.x, box.y, box.width, box.height).contains(point)) {
        continue;
      }
      if (box.kind == LaidOutBoxKind.tocEntry ||
          box.kind == LaidOutBoxKind.lineNumber ||
          box.kind == LaidOutBoxKind.footnote) {
        continue;
      }
      if (box.visual != null && box.kind != LaidOutBoxKind.tableCell) {
        background = null;
        continue;
      }
      if (box.kind == LaidOutBoxKind.equation && box.omml != null) {
        background = const Color(0xFFF7FBFF);
        continue;
      }
      final String? fill = box.fillColor;
      if (fill != null && fill.isNotEmpty) {
        background = _colorFromHex(fill);
      }
      if (background != null &&
          box.kind == LaidOutBoxKind.tableCell &&
          config.allowsSelection &&
          _cellSelected(box)) {
        background = Color.alphaBlend(_textSelectionFill, background);
      }
    }
    if (_pageUsesHeaderFooterStory(page)) {
      final LaidOutBand band = editingFooter
          ? page.footerBand
          : page.headerBand;
      if (Rect.fromLTWH(
        band.left,
        band.top,
        band.width,
        math.max(band.height, 28),
      ).contains(point)) {
        background = const Color(0xFFF7F9FC);
      }
    }
    if (background == null) return authored;
    if (_editingHeaderFooter &&
        point.dy >= page.headerBand.height &&
        point.dy < page.height - page.footerBand.height) {
      background = Color.alphaBlend(const Color(0x55F3F3F3), background);
    }
    if (glyph != null) {
      if (glyph.commentIds.isNotEmpty) {
        final bool active =
            selectedCommentId != null &&
            glyph.commentIds.contains(selectedCommentId);
        background = Color.alphaBlend(
          Color(active ? 0xFFF4B183 : 0xFFFFF2CC).withValues(alpha: 0.88),
          background,
        );
      }
      if (glyph.highlight != null) {
        background = Color.alphaBlend(
          _colorFromHex(glyph.highlight!),
          background,
        );
      }
    }
    return _theme.resolveDocumentColor(authored, background: background);
  }

  void _drawTocLeader(
    Canvas canvas,
    LaidOutLine line, {
    double? pageWidth,
    double? marginRight,
  }) {
    if (!line.tocLeader || line.glyphs.isEmpty) {
      return;
    }
    final LaidOutGlyph last = line.glyphs.last;
    final double from = last.x + last.advance + 6;
    final double numberWidth =
        (line.overlayText?.length ?? 1) * (line.overlaySize * 0.56);
    final double to = line.boxWidth > 0
        ? line.boxX + line.boxWidth - numberWidth - 4
        : WordToc.leaderEndX(
            pageWidth: pageWidth ?? laidOut.pageSize.width,
            marginRight: marginRight ?? 72,
            numberWidth: numberWidth,
          );
    if (to <= from + 8) {
      return;
    }
    final Paint dots = Paint()
      ..color = const Color(0xFF8A8A8A)
      ..strokeWidth = 0.7
      ..strokeCap = StrokeCap.round;
    final double y = line.y + line.height * 0.72;
    for (double x = from; x < to; x += 4) {
      canvas.drawCircle(Offset(x, y), 0.55, dots);
    }
  }

  String _paragraphTextAt(int index, {LaidOutLine? line}) {
    final List<WmlParagraph> paras = _storyForLine(line);
    if (paras.isEmpty) {
      return '';
    }
    return paras[index.clamp(0, paras.length - 1)].text;
  }

  List<WmlParagraph> _storyForLine(
    LaidOutLine? line, {
    List<WmlParagraph> Function()? bodyParagraphs,
  }) {
    if (storyParagraphs != null &&
        _editingHeaderFooter &&
        (line == null || _isActiveHeaderFooterLine(line))) {
      return storyParagraphs!;
    }
    if (line != null &&
        (line.isFooter || (line.overlayText != null && line.glyphs.isEmpty))) {
      final WmlSection? section = _pageSectionForLine(line);
      if (section != null) {
        final stories = line.isFooter
            ? [section.footer, section.firstFooter, section.evenFooter]
            : [section.header, section.firstHeader, section.evenHeader];
        for (final story in stories) {
          if (story.contains(line.sourceParagraph)) return story;
        }
        return line.isFooter ? section.footer : section.header;
      }
    }
    return bodyParagraphs?.call() ?? _bodyParagraphsForPaint;
  }

  List<WmlParagraph> get _bodyParagraphsForPaint =>
      _bodyParagraphsSnapshot ??= document.paragraphs.toList(growable: false);

  WmlSection? _pageSectionForLine(LaidOutLine line) {
    if (line.pageIndex < 0 || line.pageIndex >= laidOut.pages.length) {
      return document.sections.isEmpty ? null : document.sections.first;
    }
    final int sectionIndex = laidOut.pages[line.pageIndex].sectionIndex;
    if (sectionIndex < 0 || sectionIndex >= document.sections.length) {
      return null;
    }
    return document.sections[sectionIndex];
  }

  Color _colorFromHex(String hex) {
    final String resolved =
        WmlHighlight.toRgb(hex) ?? hex.replaceFirst('#', '');
    final String clean = resolved.replaceFirst('#', '');
    if (clean.length != 6) {
      return const Color(0xFF000000);
    }
    final int rgb = int.tryParse(clean, radix: 16) ?? 0;
    return Color(0xFF000000 | rgb);
  }

  List<LaidOutLine> _bodyCaretLinesOn(LaidOutPage page) {
    final paragraph = caret.paragraphIndex;
    if (paragraph < 0) return const [];
    final key = (page, paragraph);
    final cached = _bodyCaretLines[key];
    if (cached != null) return cached;
    if (_bodyCaretLines.length >= _maxTextPicturePages) {
      _bodyCaretLines.remove(_bodyCaretLines.keys.first);
    }
    return _bodyCaretLines[key] = [
      for (final line in page.lines)
        if (line.paragraphIndex == paragraph) line,
    ];
  }

  bool _isLastParagraphLine(LaidOutPage page, LaidOutLine line) =>
      !laidOut.hasBodyLineAfter(page, line);

  void _paintCaret(
    Canvas canvas,
    LaidOutLine line, {
    WmlParagraph? bodyParagraph,
  }) {
    final bool paragraphRtl = _paragraphRtl(
      line.paragraphIndex,
      line: line,
      sourceParagraph: bodyParagraph,
    );
    final String paragraph =
        line.sourceText ??
        line.sourceParagraph?.text ??
        _paragraphTextAt(line.paragraphIndex, line: line);
    CaretEngine.paintFlagged(
      canvas,
      stem: _caretPaintRect(line, paragraphRtl: paragraphRtl),
      color: _theme.caret,
      rtl: caret.rtlAtLaidOut(
        line,
        paragraphRtl: paragraphRtl,
        nearbyText: paragraph,
      ),
    );
  }

  bool _paragraphRtl(
    int paragraphIndex, {
    LaidOutLine? line,
    List<WmlParagraph> Function()? bodyParagraphs,
    WmlParagraph? sourceParagraph,
  }) {
    var para = sourceParagraph;
    if (para == null) {
      final paras = _storyForLine(line, bodyParagraphs: bodyParagraphs);
      if (paras.isEmpty) {
        return config.textDirection == TextDirection.rtl ||
            CaretEngine.deviceRtl();
      }
      para = paras[paragraphIndex.clamp(0, paras.length - 1)];
    }
    if (para.properties.rightToLeft == true) {
      return true;
    }
    if (para.properties.rightToLeft == false) {
      return false;
    }
    return para.properties.justification == WmlJustification.right ||
        OfficeTypeface.isRtlText(para.text) ||
        config.textDirection == TextDirection.rtl ||
        CaretEngine.deviceRtl();
  }

  Rect _caretPaintRect(LaidOutLine line, {required bool paragraphRtl}) {
    if (line.glyphs.isEmpty && line.overlayText != null) {
      final painter = _overlayPainter(line);
      final offsets = line.proofingOffsets;
      var displayOffset = caret.logicalIndex;
      if (offsets != null) {
        var nearestDistance = 1 << 30;
        displayOffset = 0;
        for (var index = 0; index < offsets.length; index++) {
          final source = offsets[index];
          if (source == null) continue;
          final distance = (source - caret.logicalIndex).abs();
          if (distance < nearestDistance) {
            nearestDistance = distance;
            displayOffset = index;
          }
        }
      }
      final page = line.pageIndex >= 0 && line.pageIndex < laidOut.pages.length
          ? laidOut.pages[line.pageIndex]
          : null;
      final origin = _overlayOrigin(
        line,
        painter,
        pageWidth: page?.width,
        marginRight: page == null ? null : _marginRightOf(page),
      );
      final caretOffset = painter.getOffsetForCaret(
        TextPosition(offset: displayOffset.clamp(0, line.overlayText!.length)),
        Rect.zero,
      );
      final rect = Rect.fromLTWH(
        origin + caretOffset.dx,
        _overlayY(line, painter) + caretOffset.dy,
        1,
        painter.height,
      );
      return rect;
    }
    final String paragraph =
        line.sourceText ??
        line.sourceParagraph?.text ??
        _paragraphTextAt(line.paragraphIndex, line: line);
    final double x = PaintRunText.caretXOnLine(
      line,
      caret.logicalIndex,
      paragraph: paragraph,
      themeFamily: _theme.fontFamily,
      paragraphRtl: paragraphRtl,
      contentRight: laidOut.pageSize.width - 72,
    );
    if (line.glyphs.isNotEmpty) {
      // Like Word, the caret takes the height of the text it sits after (or
      // before, at a line start), not of the line's first run.
      LaidOutGlyph marker = line.glyphs.first;
      var best = 1 << 30;
      for (final LaidOutGlyph g in line.glyphs) {
        final int index = g.glyph.logicalIndex;
        final int distance = index < caret.logicalIndex
            ? caret.logicalIndex - 1 - index
            : index - caret.logicalIndex + 1;
        if (distance < best) {
          best = distance;
          marker = g;
        }
      }
      final double size = marker.fontSize <= 0 ? 12 : marker.fontSize;
      final double ascent = size * 0.80;
      final double descent = size * 0.22;
      return Rect.fromLTWH(x, marker.y - ascent, 1.0, ascent + descent);
    }
    final double height = math.min(
      line.height,
      math.max(11.0, line.height * 0.78),
    );
    return Rect.fromLTWH(
      x,
      line.y + (line.height - height) * 0.08,
      1.0,
      height,
    );
  }
}

final class _LineProofingGeometry {
  _LineProofingGeometry(this._line);

  final LaidOutLine _line;
  late final span = CaretEngine.logicalSpan(_line);
  final _rects = <TextRange, List<Rect>>{};

  ({Object publication, List<OfficeProofingFinding> marks})? _visibleFindings;

  List<OfficeProofingFinding> findingsFor(WordProofingFindings findings) {
    final cached = _visibleFindings;
    if (cached != null && identical(cached.publication, findings.publication)) {
      return cached.marks;
    }
    final marks = findings
        .affecting(span.min, span.max)
        .toList(growable: false);
    _visibleFindings = marks.length <= 24
        ? (publication: findings.publication, marks: marks)
        : null;
    return marks;
  }

  List<Rect> rectsFor(TextRange range) {
    final cached = _rects[range];
    if (cached != null) return cached;
    final rects = rectsOn(_line, range);
    // Keep the common marks without retaining arbitrarily fragmented geometry.
    if (_rects.length < 8 && rects.length <= 16) _rects[range] = rects;
    return rects;
  }

  static List<Rect> rectsOn(LaidOutLine line, TextRange range) =>
      CaretEngine.rangeRectsOnLine(
        line,
        line.y,
        line.height,
        range.start,
        range.end,
      );
}

class _TableInsertHit {
  const _TableInsertHit({
    required this.table,
    required this.column,
    required this.index,
    required this.button,
    required this.lineStart,
    required this.lineEnd,
  });

  /// table API.
  final WmlTable table;

  /// column API.
  final bool column;

  /// index API.
  final int index;

  /// button API.
  final Rect button;

  /// lineStart API.
  final Offset lineStart;

  /// lineEnd API.
  final Offset lineEnd;

  /// axis API.
  double get axis => column ? lineStart.dx : lineStart.dy;
}

class _TableBandHit {
  const _TableBandHit({
    required this.table,
    required this.column,
    required this.index,
    required this.highlight,
  });

  /// table API.
  final WmlTable table;

  /// column API.
  final bool column;

  /// index API.
  final int index;

  /// highlight API.
  final Rect highlight;
}

class _TableGeom {
  _TableGeom(this.table);

  /// table API.
  final WmlTable table;

  /// bounds API.
  Rect bounds = Rect.zero;
  final Map<int, double> _rowTop = <int, double>{};
  final Map<int, double> _rowBottom = <int, double>{};
  final Map<int, double> _colLeft = <int, double>{};
  final Map<int, double> _colRight = <int, double>{};
  int _rowsOnPage = 0;
  int _columnsOnPage = 0;
  late final bool _hasOmittedCells = WordTable.hasRowOmissions(table);
  List<double>? _omittedGridEdges;
  late final List<_TableInsertHit> insertHits = _buildInsertHits();

  /// handleRect API.
  Rect get handleRect =>
      Rect.fromLTWH(bounds.left - 15, bounds.top - 15, 12, 12);

  /// add API.
  void add(LaidOutBox box) {
    final geometry = box.tableRowGeometry;
    final Rect rect = Rect.fromLTRB(
      box.tableGridLeft,
      math.min(box.y, geometry?.y ?? box.y),
      box.tableGridRight,
      math.max(
        box.y + box.height,
        geometry == null ? box.y + box.height : geometry.y + geometry.height,
      ),
    );
    bounds = bounds == Rect.zero ? rect : bounds.expandToInclude(rect);
    final int row = geometry?.row ?? box.tableRow ?? 0;
    final int col = box.tableGridCol ?? box.tableCol ?? 0;
    if (_hasOmittedCells && _omittedGridEdges == null) {
      final owner = table.rows.elementAtOrNull(box.tableRow ?? row);
      final cell = owner?.cells.elementAtOrNull(box.tableCol ?? -1);
      final columnEnd = col + (cell == null ? 1 : WordTable.spanOf(cell));
      final grid = table.grid;
      if (cell != null &&
          col >= 0 &&
          columnEnd <= grid.length &&
          grid.length <= 64 &&
          grid.every((width) => width.isFinite && width > 0)) {
        final weights = <double>[0];
        for (final width in grid) {
          weights.add(weights.last + width);
        }
        final scale = rect.width / (weights[columnEnd] - weights[col]);
        if (scale.isFinite && scale > 0) {
          final rtl = table.properties.rightToLeft;
          final leading = rtl
              ? rect.right + weights[col] * scale
              : rect.left - weights[col] * scale;
          _omittedGridEdges = [
            for (final weight in weights)
              rtl ? leading - weight * scale : leading + weight * scale,
          ];
        }
      }
    }
    if (_omittedGridEdges case final edges?) {
      bounds = bounds.expandToInclude(
        Rect.fromLTRB(
          math.min(edges.first, edges.last),
          rect.top,
          math.max(edges.first, edges.last),
          rect.bottom,
        ),
      );
    }
    final rowTop = geometry?.y ?? rect.top;
    final rowHeight = geometry?.height ?? rect.height;
    if (rowHeight > 0) {
      _rowsOnPage = math.max(_rowsOnPage, row + 1);
      _rowTop[row] = _minOr(_rowTop[row], rowTop);
      _rowBottom[row] = _maxOr(_rowBottom[row], rowTop + rowHeight);
    }
    _columnsOnPage = math.max(_columnsOnPage, col + 1);
    _colLeft[col] = _minOr(_colLeft[col], rect.left);
    _colRight[col] = _maxOr(_colRight[col], rect.right);
  }

  int get rowCount => math.max(table.rows.length, _rowsOnPage);

  // Table topology belongs to the published layout. The underlying legacy
  // grid may be incomplete, so preserve the model's span-aware column count.
  late final int colCount = math.max(
    WordTable.columnCount(table, includeOmitted: true),
    _columnsOnPage,
  );

  List<_TableInsertHit> _buildInsertHits() {
    final List<_TableInsertHit> hits = <_TableInsertHit>[];
    for (final boundary in rowInsertionBoundaries) {
      final double y = boundary.y;
      hits.add(
        _TableInsertHit(
          table: table,
          column: false,
          index: boundary.index,
          button: Rect.fromCircle(
            center: Offset(bounds.left - 12, y),
            radius: 7,
          ),
          lineStart: Offset(bounds.left - 12, y),
          lineEnd: Offset(bounds.right, y),
        ),
      );
    }
    if (WordTable.canInsertColumn(table)) {
      for (int i = 0; i <= colCount; i++) {
        final double x = colBoundary(i);
        hits.add(
          _TableInsertHit(
            table: table,
            column: true,
            index: i,
            button: Rect.fromCircle(
              center: Offset(x, bounds.top - 12),
              radius: 7,
            ),
            lineStart: Offset(x, bounds.top - 12),
            lineEnd: Offset(x, bounds.bottom),
          ),
        );
      }
    }
    return hits;
  }

  /// rowBoundary API.
  double rowBoundary(int index) {
    if (index <= 0) {
      return bounds.top;
    }
    if (index >= rowCount) {
      return bounds.bottom;
    }
    return _rowTop[index] ?? _rowBottom[index - 1] ?? bounds.top;
  }

  /// Actual row edges visible on this page, without synthesizing absent rows.
  ///
  /// A continuation page may start at row two while the merged cell's source
  /// owner is row zero. Its top insertion target must still be row two.
  List<({int index, double y})> get rowInsertionBoundaries {
    final rows = _rowTop.keys.toList()..sort();
    final boundaries = <int, double>{};
    for (final row in rows) {
      if (row < 0 || row >= table.rows.length) continue;
      boundaries[row] = _rowTop[row]!;
      boundaries.putIfAbsent(row + 1, () => _rowBottom[row]!);
    }
    final indexes = boundaries.keys.toList()..sort();
    return [for (final index in indexes) (index: index, y: boundaries[index]!)];
  }

  /// colBoundary API.
  double colBoundary(int index) {
    if (_omittedGridEdges case final edges? when edges.length == colCount + 1) {
      return edges[index.clamp(0, colCount)];
    }
    if (index <= 0) {
      return bounds.left;
    }
    if (index >= colCount) {
      return bounds.right;
    }
    return _colLeft[index] ?? _colRight[index - 1] ?? bounds.left;
  }

  /// rowIndexAt API.
  int rowIndexAt(double y, {bool clamp = false}) {
    if (rowCount <= 0) {
      return -1;
    }
    if (y < rowBoundary(0)) {
      return clamp ? 0 : -1;
    }
    for (int i = 0; i < rowCount; i++) {
      if (y < rowBoundary(i + 1)) {
        return i;
      }
    }
    return clamp
        ? rowCount - 1
        : (y <= rowBoundary(rowCount) ? rowCount - 1 : -1);
  }

  /// colIndexAt API.
  int colIndexAt(double x, {bool clamp = false}) {
    if (colCount <= 0) return -1;
    final rtl = colBoundary(0) > colBoundary(colCount);
    double edge(int index) => rtl ? -colBoundary(index) : colBoundary(index);
    final coordinate = rtl ? -x : x;
    if (coordinate < edge(0)) return clamp ? 0 : -1;
    for (int i = 0; i < colCount; i++) {
      if (coordinate < edge(i + 1)) return i;
    }
    return clamp || coordinate <= edge(colCount) ? colCount - 1 : -1;
  }

  /// rowBand API.
  Rect rowBand(int from, int to) {
    final int a = from < to ? from : to;
    final int b = from > to ? from : to;
    return Rect.fromLTRB(
      bounds.left,
      rowBoundary(a),
      bounds.right,
      rowBoundary(b + 1),
    );
  }

  /// colBand API.
  Rect colBand(int from, int to) {
    final int a = from < to ? from : to;
    final int b = from > to ? from : to;
    final first = colBoundary(a);
    final last = colBoundary(b + 1);
    return Rect.fromLTRB(
      math.min(first, last),
      bounds.top,
      math.max(first, last),
      bounds.bottom,
    );
  }

  static double _minOr(double? current, double next) {
    return current == null || next < current ? next : current;
  }

  static double _maxOr(double? current, double next) {
    return current == null || next > current ? next : current;
  }
}

class _RulerView {
  const _RulerView({
    required this.pageLeft,
    required this.pageTop,
    required this.scale,
    required this.pageWidth,
    required this.pageHeight,
    required this.margins,
    required this.indent,
    required this.tabs,
    required this.rtl,
    required this.contentLeft,
    required this.contentRight,
  });

  final double pageLeft;
  final double pageTop;
  final double scale;
  final double pageWidth;
  final double pageHeight;
  final WmlPageMargins margins;
  final WmlIndent indent;
  final List<WmlTabStop> tabs;
  final bool rtl;
  final double contentLeft;
  final double contentRight;
}
