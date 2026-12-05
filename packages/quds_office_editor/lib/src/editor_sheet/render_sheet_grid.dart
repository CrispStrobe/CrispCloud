import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:quds_office_engine/quds_office_engine.dart';

import '../core/virtual_viewport.dart';
import '../core/viewport_scroll_motion.dart';
import '../embed/office_context_menu.dart';
import '../embed/office_host_fonts.dart';
import '../embed/office_theme.dart';
import '../editor_word/caret_engine.dart';
import '../editor_word/paint_run_text.dart';
import '../editor_slide/transform_handles.dart';
import '../ui_components/office_chrome.dart';
import '../visual/paint_office_visual.dart';
import 'formula_ref_style.dart';
import 'selection_matrix.dart';
import 'sheet_scroll_extent.dart';

enum _HeaderDrag { none, rows, columns }

typedef _DrawingPane = (bool frozenRows, bool frozenCols);
typedef _DrawingSpan = ({int index, double top, double bottom});

/// Class SheetGrid.
class SheetGrid extends LeafRenderObjectWidget {
  /// SheetGrid API.
  const SheetGrid({
    super.key,
    required this.sheet,
    this.workbook,
    required this.selection,
    this.rowHeight = 20,
    this.colWidth = 64,
    this.frozenRows = 0,
    this.frozenCols = 0,
    this.formulaBar = '',
    this.nameBox = '',
    this.config = const OfficeSurfaceConfig(),
    this.hasFocus = false,
    this.semanticsLabel = '',
    this.semanticsValue = '',
    this.viewport,
    this.selectedDrawingIndex,
    this.editing = false,
    this.editText = '',
    this.editCaret = 0,
    this.editBase = 0,
    this.cellLabel,
    this.onChanged,
    this.onViewportChanged,
    this.onActivate,
    this.onSelectDrawing,
    this.onActivateDrawing,
    this.onPlaceEditCaret,
    this.onCommitEdit,
    this.onPointRef,
    this.functionSuggestions = const <FormulaFnDoc>[],
    this.functionSuggestionIndex = 0,
    this.functionTooltipArabic = false,
    this.onHighlightFunction,
    this.onApplyFunction,
    this.onResizeColumn,
    this.onResizeRow,
    this.onCommitResize,
    this.onBeginDrawingTransform,
    this.onMoveDrawing,
    this.onResizeDrawing,
    this.onCommitDrawingTransform,
    this.onContextMenu,
    this.onInsertRowAt,
    this.onInsertColAt,
    this.findHits = const <OfficeFindHit>[],
    this.activeFindIndex = -1,
  });

  /// sheet API.
  final SmlWorksheet sheet;

  /// Owner for cross-sheet conditional predicates and defined names.
  final SmlWorkbook? workbook;

  /// selection API.
  final SelectionMatrix selection;

  /// rowHeight API.
  final double rowHeight;

  /// colWidth API.
  final double colWidth;

  /// frozenRows API.
  final int frozenRows;

  /// frozenCols API.
  final int frozenCols;

  /// formulaBar API.
  final String formulaBar;

  /// Name box: a defined name, or the selection address.
  final String nameBox;

  /// config API.
  final OfficeSurfaceConfig config;

  /// hasFocus API.
  final bool hasFocus;

  /// semanticsLabel API.
  final String semanticsLabel;

  /// semanticsValue API.
  final String semanticsValue;

  /// viewport API.
  final VirtualViewport? viewport;

  /// selectedDrawingIndex API.
  final int? selectedDrawingIndex;

  /// editing API.
  final bool editing;

  /// editText API.
  final String editText;

  /// editCaret API.
  final int editCaret;

  /// editBase API.
  final int editBase;

  /// Function API.
  final String Function(SmlCell cell)? cellLabel;

  /// onChanged API.
  final VoidCallback? onChanged;

  /// Reports whether a pointer-driven viewport change also changed zoom.
  final ValueChanged<bool>? onViewportChanged;

  /// onActivate API.
  final VoidCallback? onActivate;

  /// onSelectDrawing API.
  final ValueChanged<int?>? onSelectDrawing;

  /// onActivateDrawing API.
  final VoidCallback? onActivateDrawing;

  /// onPlaceEditCaret API.
  final ValueChanged<int>? onPlaceEditCaret;

  /// onCommitEdit API.
  final VoidCallback? onCommitEdit;

  /// Function API.
  final void Function(SmlCellRef ref, {required bool extend})? onPointRef;

  /// functionSuggestions API.
  final List<FormulaFnDoc> functionSuggestions;

  /// functionSuggestionIndex API.
  final int functionSuggestionIndex;

  /// functionTooltipArabic API.
  final bool functionTooltipArabic;

  /// onHighlightFunction API.
  final ValueChanged<int>? onHighlightFunction;

  /// onApplyFunction API.
  final ValueChanged<int>? onApplyFunction;

  /// Function API.
  final void Function(int col, double width)? onResizeColumn;

  /// Function API.
  final void Function(int row, double height)? onResizeRow;

  /// onCommitResize API.
  final VoidCallback? onCommitResize;

  /// onBeginDrawingTransform API.
  final VoidCallback? onBeginDrawingTransform;

  /// Function API.
  final void Function(double dx, double dy)? onMoveDrawing;

  /// Function API.
  final void Function({
    required double left,
    required double top,
    required double width,
    required double height,
  })?
  /// onResizeDrawing API.
  onResizeDrawing;

  /// onCommitDrawingTransform API.
  final VoidCallback? onCommitDrawingTransform;

  /// onContextMenu API.
  final ValueChanged<OfficeContextHit>? onContextMenu;

  /// onInsertRowAt API.
  final ValueChanged<int>? onInsertRowAt;

  /// onInsertColAt API.
  final ValueChanged<int>? onInsertColAt;

  /// findHits API.
  final List<OfficeFindHit> findHits;

  /// activeFindIndex API.
  final int activeFindIndex;

  @override
  /// createRenderObject API.
  RenderSheetGrid createRenderObject(BuildContext context) {
    return RenderSheetGrid(
      sheet: sheet,
      workbook: workbook,
      selection: selection,
      rowHeight: rowHeight,
      colWidth: colWidth,
      frozenRows: frozenRows,
      frozenCols: frozenCols,
      formulaBar: formulaBar,
      nameBox: nameBox,
      config: config,
      hasFocus: hasFocus,
      semanticsLabel: semanticsLabel,
      semanticsValue: semanticsValue,
      viewport: viewport ?? VirtualViewport(),
      selectedDrawingIndex: selectedDrawingIndex,
      editing: editing,
      editText: editText,
      editCaret: editCaret,
      editBase: editBase,
      cellLabel: cellLabel,
      onChanged: onChanged,
      onViewportChanged: onViewportChanged,
      onActivate: onActivate,
      onSelectDrawing: onSelectDrawing,
      onActivateDrawing: onActivateDrawing,
      onPlaceEditCaret: onPlaceEditCaret,
      onCommitEdit: onCommitEdit,
      onPointRef: onPointRef,
      functionSuggestions: functionSuggestions,
      functionSuggestionIndex: functionSuggestionIndex,
      functionTooltipArabic: functionTooltipArabic,
      onHighlightFunction: onHighlightFunction,
      onApplyFunction: onApplyFunction,
      onResizeColumn: onResizeColumn,
      onResizeRow: onResizeRow,
      onCommitResize: onCommitResize,
      onBeginDrawingTransform: onBeginDrawingTransform,
      onMoveDrawing: onMoveDrawing,
      onResizeDrawing: onResizeDrawing,
      onCommitDrawingTransform: onCommitDrawingTransform,
      onContextMenu: onContextMenu,
      onInsertRowAt: onInsertRowAt,
      onInsertColAt: onInsertColAt,
      findHits: findHits,
      activeFindIndex: activeFindIndex,
    );
  }

  @override
  /// updateRenderObject API.
  void updateRenderObject(BuildContext context, RenderSheetGrid renderObject) {
    renderObject
      ..sheet = sheet
      ..workbook = workbook
      ..selection = selection
      ..rowHeight = rowHeight
      ..colWidth = colWidth
      ..frozenRows = frozenRows
      ..frozenCols = frozenCols
      ..formulaBar = formulaBar
      ..nameBox = nameBox
      ..config = config
      ..hasFocus = hasFocus
      ..semanticsLabel = semanticsLabel
      ..semanticsValue = semanticsValue
      ..selectedDrawingIndex = selectedDrawingIndex
      ..editing = editing
      ..editText = editText
      ..editCaret = editCaret
      ..editBase = editBase
      ..cellLabel = cellLabel
      ..onChanged = onChanged
      ..onViewportChanged = onViewportChanged
      ..onActivate = onActivate
      ..onSelectDrawing = onSelectDrawing
      ..onActivateDrawing = onActivateDrawing
      ..onPlaceEditCaret = onPlaceEditCaret
      ..onCommitEdit = onCommitEdit
      ..onPointRef = onPointRef
      ..functionSuggestions = functionSuggestions
      ..functionSuggestionIndex = functionSuggestionIndex
      ..functionTooltipArabic = functionTooltipArabic
      ..onHighlightFunction = onHighlightFunction
      ..onApplyFunction = onApplyFunction
      ..onResizeColumn = onResizeColumn
      ..onResizeRow = onResizeRow
      ..onCommitResize = onCommitResize
      ..onBeginDrawingTransform = onBeginDrawingTransform
      ..onMoveDrawing = onMoveDrawing
      ..onResizeDrawing = onResizeDrawing
      ..onCommitDrawingTransform = onCommitDrawingTransform
      ..onContextMenu = onContextMenu
      ..onInsertRowAt = onInsertRowAt
      ..onInsertColAt = onInsertColAt
      ..findHits = findHits
      ..activeFindIndex = activeFindIndex;
    if (viewport != null && !identical(renderObject.viewport, viewport)) {
      renderObject._scrollMotion.stop();
      renderObject.viewport = viewport!;
    }
    renderObject.markNeedsPaint();
  }
}

/// Class RenderSheetGrid.
class RenderSheetGrid extends RenderBox
    with RelayoutWhenSystemFontsChangeMixin
    implements MouseTrackerAnnotation {
  /// RenderSheetGrid API.
  RenderSheetGrid({
    required this.sheet,
    this.workbook,
    required this.selection,
    required this.rowHeight,
    required this.colWidth,
    required this.frozenRows,
    required this.frozenCols,
    required this.formulaBar,
    required this.nameBox,
    required this.config,
    required this.hasFocus,
    required this.semanticsLabel,
    required this.semanticsValue,
    required this.viewport,
    this.selectedDrawingIndex,
    this.editing = false,
    this.editText = '',
    this.editCaret = 0,
    this.editBase = 0,
    this.cellLabel,
    this.onChanged,
    this.onViewportChanged,
    this.onActivate,
    this.onSelectDrawing,
    this.onActivateDrawing,
    this.onPlaceEditCaret,
    this.onCommitEdit,
    this.onPointRef,
    this.functionSuggestions = const <FormulaFnDoc>[],
    this.functionSuggestionIndex = 0,
    this.functionTooltipArabic = false,
    this.onHighlightFunction,
    this.onApplyFunction,
    this.onResizeColumn,
    this.onResizeRow,
    this.onCommitResize,
    this.onBeginDrawingTransform,
    this.onMoveDrawing,
    this.onResizeDrawing,
    this.onCommitDrawingTransform,
    this.onContextMenu,
    this.onInsertRowAt,
    this.onInsertColAt,
    this.findHits = const <OfficeFindHit>[],
    this.activeFindIndex = -1,
  });

  /// sheet API.
  SmlWorksheet sheet;

  /// Owner for cross-sheet conditional predicates and defined names.
  SmlWorkbook? workbook;

  /// selection API.
  SelectionMatrix selection;

  /// rowHeight API.
  double rowHeight;

  /// colWidth API.
  double colWidth;

  /// frozenRows API.
  int frozenRows;

  /// frozenCols API.
  int frozenCols;

  /// formulaBar API.
  String formulaBar;

  /// nameBox API.
  String nameBox;

  /// config API.
  OfficeSurfaceConfig config;

  /// hasFocus API.
  bool hasFocus;

  /// semanticsLabel API.
  String semanticsLabel;

  /// semanticsValue API.
  String semanticsValue;

  /// viewport API.
  VirtualViewport viewport;

  /// selectedDrawingIndex API.
  int? selectedDrawingIndex;

  /// editing API.
  bool editing;

  /// editText API.
  String editText;

  /// editCaret API.
  int editCaret;

  /// editBase API.
  int editBase;

  /// Function API.
  String Function(SmlCell cell)? cellLabel;

  /// onChanged API.
  VoidCallback? onChanged;
  ValueChanged<bool>? onViewportChanged;

  /// onActivate API.
  VoidCallback? onActivate;

  /// onSelectDrawing API.
  ValueChanged<int?>? onSelectDrawing;

  /// onActivateDrawing API.
  VoidCallback? onActivateDrawing;

  /// onPlaceEditCaret API.
  ValueChanged<int>? onPlaceEditCaret;

  /// onCommitEdit API.
  VoidCallback? onCommitEdit;

  /// Function API.
  void Function(SmlCellRef ref, {required bool extend})? onPointRef;

  /// functionSuggestions API.
  List<FormulaFnDoc> functionSuggestions;

  /// functionSuggestionIndex API.
  int functionSuggestionIndex;

  /// functionTooltipArabic API.
  bool functionTooltipArabic;

  /// onHighlightFunction API.
  ValueChanged<int>? onHighlightFunction;

  /// onApplyFunction API.
  ValueChanged<int>? onApplyFunction;

  /// Function API.
  void Function(int col, double width)? onResizeColumn;

  /// Function API.
  void Function(int row, double height)? onResizeRow;

  /// onCommitResize API.
  VoidCallback? onCommitResize;

  /// onBeginDrawingTransform API.
  VoidCallback? onBeginDrawingTransform;

  /// Function API.
  void Function(double dx, double dy)? onMoveDrawing;

  /// Function API.
  void Function({
    required double left,
    required double top,
    required double width,
    required double height,
  })?
  /// onResizeDrawing API.
  onResizeDrawing;

  /// onCommitDrawingTransform API.
  VoidCallback? onCommitDrawingTransform;

  /// onContextMenu API.
  ValueChanged<OfficeContextHit>? onContextMenu;

  /// onInsertRowAt API.
  ValueChanged<int>? onInsertRowAt;

  /// onInsertColAt API.
  ValueChanged<int>? onInsertColAt;

  /// findHits API.
  List<OfficeFindHit> findHits;

  /// activeFindIndex API.
  int activeFindIndex;
  DateTime? _lastTap;
  Rect? _functionListRect;
  PanGestureRecognizer? _pan;
  Offset? _hoverLocal;
  int? _resizeCol;
  int? _resizeRow;
  double _resizeStart = 0;
  double _resizeAccum = 0;
  int? _drawingHandle;
  var _drawingMove = false;
  var _scrollH = false;
  var _scrollV = false;
  var _panZoomScale = 1.0;

  /// none API.
  var _headerDrag = _HeaderDrag.none;
  static const double _scrollBar = 12;

  /// VisualImageCache API.
  final VisualImageCache _images = VisualImageCache(
    decodedByteBudget: 32 * 1024 * 1024,
  );

  final _cellTextPainters = <_CellTextLayout, TextPainter>{};
  final _headerLabels = <(bool, int, double, Color, String?), ui.Paragraph>{};
  ui.Picture? _formulaBarPicture;
  double? _formulaBarWidth;
  Set<(int, int)>? _commentCoordinates;
  Map<(int, int), SmlSparkline>? _sparklinesByCell;
  final _panePictures = <(bool, bool), _SheetPanePictures>{};
  Map<_DrawingPane, _SheetDrawingIndex>? _drawingIndices;
  late final _scrollMotion = ViewportScrollMotion(
    _panViewport,
    () => viewport.origin,
  );
  SmlConditionalResolver? _conditionalResolver;
  (int, int, int)? _conditionalDay;
  final _rowHeights = <int, double>{};
  _SheetAxisOffsets? _columnOffsets;
  _SheetAxisOffsets? _rowOffsets;
  Map<String, int>? _findHitIndices;
  Size? _scrollContentSize;
  double? _scrollContentScale;

  @override
  bool get isRepaintBoundary => true;

  @override
  void markNeedsPaint() {
    // Model and selection updates use this path. Panning preserves geometry
    // and extent caches because it changes only their screen position.
    _scrollContentSize = null;
    _rowOffsets = null;
    _columnOffsets = null;
    _rowHeights.clear();
    _findHitIndices = null;
    _conditionalResolver = null;
    _commentCoordinates = null;
    _sparklinesByCell = null;
    _drawingIndices = null;
    _clearFormulaBarPicture();
    _clearPanePictures();
    super.markNeedsPaint();
  }

  void _clearPanePictures() {
    for (final entry in _panePictures.values) {
      entry.dispose();
    }
    _panePictures.clear();
  }

  @override
  void systemFontsDidChange() {
    _clearHeaderLabels();
    _clearCellTextPainters();
    markNeedsPaint();
    super.systemFontsDidChange();
  }

  @override
  void dispose() {
    _scrollMotion.dispose();
    _clearPanePictures();
    _clearHeaderLabels();
    _clearFormulaBarPicture();
    _clearCellTextPainters();
    _images.dispose();
    super.dispose();
  }

  void _clearHeaderLabels() {
    for (final paragraph in _headerLabels.values) {
      paragraph.dispose();
    }
    _headerLabels.clear();
  }

  void _clearFormulaBarPicture() {
    _formulaBarPicture?.dispose();
    _formulaBarPicture = null;
  }

  /// theme API.
  OfficeTheme get _theme => config.theme;

  double get _barH => config.showFormulaBar ? 28 : 0;
  double get _headH => config.showGridHeaders ? 20 : 0;
  double get _headW => config.showGridHeaders ? 28 : 0;

  /// rightToLeft API.
  bool get _rtl => sheet.rightToLeft;
  double get _rowHeadLeft => _rtl ? size.width - _headW : 0;
  static const double _resizeSlop = 4;

  /// excelColumnCount API.
  static const int _excelCols = SmlWorksheet.excelColumnCount;

  /// excelRowCount API.
  static const int _excelRows = SmlWorksheet.excelRowCount;

  @override
  /// cursor API.
  MouseCursor get cursor => _cursorFor(_hoverLocal);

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

  MouseCursor _cursorFor(Offset? local) {
    if (local == null || !config.allowsMutation) {
      return SystemMouseCursors.basic;
    }
    if (_sheetInsertHit(local) != null) {
      return SystemMouseCursors.click;
    }
    if (_hitColResize(local) != null) {
      return SystemMouseCursors.resizeColumn;
    }
    if (_hitRowResize(local) != null) {
      return SystemMouseCursors.resizeRow;
    }
    if (_hitScrollBar(local) != null) {
      return SystemMouseCursors.grab;
    }
    final int? handle = _hitDrawingHandle(local);
    if (handle != null) {
      return _cursorForHandle(handle);
    }
    if (selectedDrawingIndex != null &&
        _hitDrawing(local) == selectedDrawingIndex) {
      return SystemMouseCursors.move;
    }
    return SystemMouseCursors.basic;
  }

  static MouseCursor _cursorForHandle(int handle) {
    return switch (handle) {
      0 || 4 => SystemMouseCursors.resizeUpLeftDownRight,
      2 || 6 => SystemMouseCursors.resizeUpRightDownLeft,
      1 || 5 => SystemMouseCursors.resizeUpDown,
      _ => SystemMouseCursors.resizeLeftRight,
    };
  }

  /// columnWidth API.
  double _colWAt(int col) {
    final hidden = sheet.columnProperties[col]?['hidden'];
    if (hidden == '1' || hidden == 'true') return 0;
    return sheet.columnWidth(col) * viewport.scale;
  }

  /// rowHeightAt API.
  double _rowHAt(int row) {
    final cached = _rowHeights[row];
    if (cached != null) return cached * viewport.scale;
    if (_rowHeights.length >= 512) _rowHeights.remove(_rowHeights.keys.first);
    final height = _rowHeights[row] = sheet.rowHeightAt(row);
    return height * viewport.scale;
  }

  double _columnLeft(int col) {
    final index = col.clamp(0, _excelCols);
    if (sheet.columnWidths.isEmpty) return sheet.columnLeft(index);
    return _columns.offset(index);
  }

  _SheetAxisOffsets get _columns => _columnOffsets ??= _SheetAxisOffsets(
    sheet.columnWidths,
    sheet.effectiveDefaultColumnWidthPx,
    _excelCols,
  );

  double _rowTop(int row) {
    final index = row.clamp(0, _excelRows);
    if (sheet.rowHeights.isEmpty) return sheet.rowTop(index);
    return _rows.offset(index);
  }

  _SheetAxisOffsets get _rows => _rowOffsets ??= _SheetAxisOffsets(
    sheet.rowHeights,
    sheet.effectiveDefaultRowHeightPx,
    _excelRows,
  );

  int _columnAt(double x) => sheet.columnWidths.isEmpty
      ? sheet.columnAt(x)
      : _columns.indexAt(x, _excelCols);

  int _rowAt(double y) =>
      sheet.rowHeights.isEmpty ||
          sheet.hiddenRows.isNotEmpty ||
          sheet.autoFilter != null
      ? sheet.rowAt(y)
      : _rows.indexAt(y, _excelRows);

  int get _fr {
    final int n = frozenRows > 0 ? frozenRows : sheet.freezeRows;
    return n.clamp(0, _excelRows);
  }

  int get _fc {
    final int n = frozenCols > 0 ? frozenCols : sheet.freezeCols;
    return n.clamp(0, _excelCols);
  }

  /// columnLeft API.
  double get _frozenW => _columnLeft(_fc) * viewport.scale;

  /// rowTop API.
  double get _frozenH => _rowTop(_fr) * viewport.scale;

  Rect get _unfrozenRect {
    if (_rtl) {
      return Rect.fromLTRB(
        0,
        _barH + _headH + _frozenH,
        size.width - _headW - _frozenW,
        size.height,
      );
    }
    return Rect.fromLTRB(
      _headW + _frozenW,
      _barH + _headH + _frozenH,
      size.width,
      size.height,
    );
  }

  Rect get _frozenRowScrollRect {
    if (_rtl) {
      return Rect.fromLTRB(
        0,
        _barH + _headH,
        size.width - _headW - _frozenW,
        _barH + _headH + _frozenH,
      );
    }
    return Rect.fromLTRB(
      _headW + _frozenW,
      _barH + _headH,
      size.width,
      _barH + _headH + _frozenH,
    );
  }

  Rect get _frozenColBand {
    if (_rtl) {
      return Rect.fromLTWH(
        size.width - _headW - _frozenW,
        _barH + _headH + _frozenH,
        _frozenW,
        size.height - _barH - _headH - _frozenH,
      );
    }
    return Rect.fromLTWH(
      _headW,
      _barH + _headH + _frozenH,
      _frozenW,
      size.height - _barH - _headH - _frozenH,
    );
  }

  Rect get _frozenCornerRect {
    if (_rtl) {
      return Rect.fromLTWH(
        size.width - _headW - _frozenW,
        _barH + _headH,
        _frozenW,
        _frozenH,
      );
    }
    return Rect.fromLTWH(_headW, _barH + _headH, _frozenW, _frozenH);
  }

  Rect get _scrollColHeaderRect {
    if (_rtl) {
      return Rect.fromLTWH(0, _barH, size.width - _headW - _frozenW, _headH);
    }
    return Rect.fromLTWH(_headW + _frozenW, _barH, size.width, _headH);
  }

  Rect get _frozenColHeaderRect {
    if (_rtl) {
      return Rect.fromLTWH(
        size.width - _headW - _frozenW,
        _barH,
        _frozenW,
        _headH,
      );
    }
    return Rect.fromLTWH(_headW, _barH, _frozenW, _headH);
  }

  Rect get _scrollRowHeaderRect {
    return Rect.fromLTWH(
      _rowHeadLeft,
      _barH + _headH + _frozenH,
      _headW,
      size.height,
    );
  }

  int _findHitIndex(int col, int row) {
    if (findHits.isEmpty) return -1;
    final indices = _findHitIndices ??= <String, int>{
      for (var i = findHits.length - 1; i >= 0; i--)
        if (findHits[i].a1 case final a1?)
          if (findHits[i].sheetName == null ||
              findHits[i].sheetName == sheet.name)
            a1: i,
    };
    if (indices.isEmpty) return -1;
    return indices[SmlCellRef(col, row).a1] ?? -1;
  }

  void _paintNativeBorders(Canvas canvas, int r0, int r1, int c0, int c1) {
    final styles = workbook?.styles;
    if (styles == null) return;
    final paint = ui.Paint()..isAntiAlias = false;
    void stroke(SmlBorderEdge? edge, Offset from, Offset to) {
      if (edge == null) return;
      paint
        ..color = _rgbColor(edge.color) ?? const Color(0xFF000000)
        ..strokeWidth = edge.widthPoints * 4 / 3;
      if (edge.isDouble) {
        final width = paint.strokeWidth;
        final offset = from.dx == to.dx ? Offset(width, 0) : Offset(0, width);
        canvas.drawLine(from - offset, to - offset, paint);
        canvas.drawLine(from + offset, to + offset, paint);
      } else {
        canvas.drawLine(from, to, paint);
      }
    }

    for (int row = r0; row < r1; row++) {
      for (int col = c0; col < c1; col++) {
        final ref = SmlCellRef(col, row);
        final cell = sheet.cellOrNull(ref);
        final border = cell == null ? null : styles.bordersAt(cell.styleIndex);
        if (border == null) continue;
        final rect = _cellRect(col, row);
        if (rect.isEmpty) continue;
        final merge = sheet.mergeAtRef(ref);
        final firstCol = sheet.rightToLeft ? merge?.c1 : merge?.c0;
        final lastCol = sheet.rightToLeft ? merge?.c0 : merge?.c1;
        if (merge == null || col == firstCol) {
          stroke(border.left, rect.topLeft, rect.bottomLeft);
        }
        if (merge == null || col == lastCol) {
          stroke(border.right, rect.topRight, rect.bottomRight);
        }
        if (merge == null || row == merge.r0) {
          stroke(border.top, rect.topLeft, rect.topRight);
        }
        if (merge == null || row == merge.r1) {
          stroke(border.bottom, rect.bottomLeft, rect.bottomRight);
        }
      }
    }
  }

  void _paintCellRange(
    Canvas canvas, {
    required int r0,
    required int r1,
    required int c0,
    required int c1,
    required List<(FormulaRefSpan, Color)> formulaRefs,
    required SmlConditionalResolver? conditionalFormats,
    Canvas? borderLayer,
    Canvas? contentLayer,
  }) {
    if (r1 <= r0 || c1 <= c0) {
      return;
    }
    for (int r = r0; r < r1; r++) {
      for (int c = c0; c < c1; c++) {
        final SmlMerge? merge = sheet.mergeAt(c, r);
        if (merge != null && !_mergePaintOrigin(merge, c, r, c0, r0)) {
          continue;
        }
        final ui.Rect cell = merge == null
            ? _cellRect(c, r)
            : _fullMergeRect(merge);
        if (cell.width <= 0 || cell.height <= 0) {
          continue;
        }
        final SmlCell? styled = sheet.cellOrNull(
          SmlCellRef(merge?.c0 ?? c, merge?.r0 ?? r),
        );
        final conditional =
            conditionalFormats?.resolve(
              SmlCellRef(merge?.c0 ?? c, merge?.r0 ?? r),
            ) ??
            const SmlConditionalStyle();
        final Color? fill = _rgbColor(conditional.fillRgb ?? styled?.fillRgb);
        final Color? band = fill == null ? _tableBand(c, r) : null;
        if (fill != null) {
          canvas.drawRect(cell, ui.Paint()..color = fill);
        } else if (band != null) {
          canvas.drawRect(cell, ui.Paint()..color = band);
        }
        if (conditional.iconSetIndex case final iconIndex?) {
          const palette = <Color>[
            Color(0xFF63BE7B),
            Color(0xFFFFEB84),
            Color(0xFFF8696B),
            Color(0xFF9E9E9E),
            Color(0xFF5B9BD5),
          ];
          final color = palette[iconIndex.clamp(0, palette.length - 1)];
          final center = ui.Offset(cell.left + 7, cell.top + cell.height / 2);
          canvas.drawCircle(center, 4, ui.Paint()..color = color);
        }
        if (conditional.dataBarFraction case final fraction?) {
          final barColor =
              _rgbColor(conditional.dataBarColor) ?? const Color(0xFF638EC6);
          final bar = ui.Rect.fromLTWH(
            cell.left + 1,
            cell.top + 1,
            ((cell.width - 2) * fraction).clamp(0, cell.width - 2),
            cell.height - 2,
          );
          canvas.drawRect(
            bar,
            ui.Paint()..color = barColor.withValues(alpha: 0.72),
          );
        }
        final bool focusCell = _isEditCell(c, r, merge);
        final bool isEdit = editing && focusCell;
        if (isEdit) {
          canvas.drawRect(cell, ui.Paint()..color = _theme.pageBackground);
        } else if (config.allowsSelection &&
            (merge == null
                ? selection.contains(SmlCellRef(c, r))
                : _mergeSelected(merge))) {
          canvas.drawRect(cell, ui.Paint()..color = _theme.selectionFill);
        }
        final int findIndex = _findHitIndex(merge?.c0 ?? c, merge?.r0 ?? r);
        if (findIndex >= 0) {
          canvas.drawRect(
            cell,
            ui.Paint()
              ..color = findIndex == activeFindIndex
                  ? const Color(0x99F4B183)
                  : const Color(0x66FFE699),
          );
        }
        if (config.showGridlines || focusCell) {
          canvas.drawRect(
            cell,
            ui.Paint()
              ..color = focusCell ? _theme.selectionStroke : _theme.gridLine
              ..style = ui.PaintingStyle.stroke
              ..strokeWidth = focusCell ? 1.8 : 1,
          );
        }
      }
    }
    _paintNativeBorders(borderLayer ?? canvas, r0, r1, c0, c1);
    if (formulaRefs.isNotEmpty) {
      _paintFormulaRefs(canvas, refs: formulaRefs, borders: false);
      if (editing) {
        final SmlMerge? editMerge = sheet.mergeAtRef(selection.focus);
        final ui.Rect editCell = editMerge == null
            ? _cellRect(selection.focus.col, selection.focus.row)
            : _fullMergeRect(editMerge);
        canvas.drawRect(editCell, ui.Paint()..color = _theme.pageBackground);
        if (config.showGridlines) {
          canvas.drawRect(
            editCell,
            ui.Paint()
              ..color = _theme.focusRing
              ..style = ui.PaintingStyle.stroke
              ..strokeWidth = 1.6,
          );
        }
      }
    }
    final ink = contentLayer ?? canvas;
    for (int r = r0; r < r1; r++) {
      for (int c = c0; c < c1; c++) {
        final SmlMerge? merge = sheet.mergeAt(c, r);
        if (merge != null && !_mergePaintOrigin(merge, c, r, c0, r0)) {
          continue;
        }
        final int textCol = merge?.c0 ?? c;
        final int textRow = merge?.r0 ?? r;
        final ui.Rect cell = merge == null
            ? _cellRect(c, r)
            : _fullMergeRect(merge);
        if (cell.width <= 0 || cell.height <= 0) {
          continue;
        }
        final bool isEdit = editing && _isEditCell(c, r, merge);
        final ref = SmlCellRef(textCol, textRow);
        final SmlCell data = sheet.cellOrNull(ref) ?? SmlCell(ref: ref);
        final conditional =
            conditionalFormats?.resolve(ref) ?? const SmlConditionalStyle();
        final String label = isEdit
            ? editText
            : (cellLabel?.call(data) ?? data.asString);
        final Color? fill = _rgbColor(conditional.fillRgb ?? data.fillRgb);
        if (!isEdit && fill != null && _isFillMark(label)) {
          continue;
        }
        if (label.isNotEmpty || isEdit) {
          // Leave the icon's leading slot clear. Otherwise a numeric glyph
          // can cover the marker completely (especially with dense fonts).
          final textCell = !isEdit && conditional.iconSetIndex != null
              ? ui.Rect.fromLTRB(
                  cell.left + (cell.width < 14.0 ? cell.width : 14.0),
                  cell.top,
                  cell.right,
                  cell.bottom,
                )
              : cell;
          Color background = isEdit
              ? _theme.pageBackground
              : fill ?? _tableBand(textCol, textRow) ?? _theme.pageBackground;
          Rect? dataBarRect;
          Color? dataBarBackground;
          final double? fraction = conditional.dataBarFraction;
          if (!isEdit && fraction != null) {
            dataBarRect = Rect.fromLTWH(
              cell.left + 1,
              cell.top + 1,
              ((cell.width - 2) * fraction).clamp(0, cell.width - 2),
              cell.height - 2,
            );
            dataBarBackground = Color.alphaBlend(
              (_rgbColor(conditional.dataBarColor) ?? const Color(0xFF638EC6))
                  .withValues(alpha: 0.72),
              background,
            );
          }
          void tintBackground(Color tint) {
            background = Color.alphaBlend(tint, background);
            if (dataBarBackground != null) {
              dataBarBackground = Color.alphaBlend(tint, dataBarBackground!);
            }
          }

          if (!isEdit &&
              config.allowsSelection &&
              (merge == null
                  ? selection.contains(ref)
                  : _mergeSelected(merge))) {
            tintBackground(_theme.selectionFill);
          }
          final int findIndex = _findHitIndex(textCol, textRow);
          if (!isEdit && findIndex >= 0) {
            tintBackground(
              findIndex == activeFindIndex
                  ? const Color(0x99F4B183)
                  : const Color(0x66FFE699),
            );
          }
          _paintCellText(
            ink,
            _indentedTextRect(textCell, data),
            label,
            isEdit: isEdit,
            align:
                !isEdit &&
                    data.horizontalAlign == SmlHAlign.general &&
                    data.value is num
                ? SmlHAlign.right
                : data.horizontalAlign,
            vertical: workbook?.styles?.verticalAlignAt(data.styleIndex),
            color: _rgbColor(conditional.fontRgb ?? data.fontRgb),
            background: background,
            dataBarRect: dataBarRect,
            dataBarBackground: dataBarBackground,
            bold: data.fontBold,
            fontSize: _cellTextSize(data),
            fontFamily: data.fontFamily,
            wrap:
                data.wrapText ??
                workbook?.styles?.wrapAt(data.styleIndex) ??
                false,
          );
        }
        _paintCellChrome(ink, cell, textCol, textRow);
      }
    }
    if (formulaRefs.isNotEmpty) {
      _paintFormulaRefs(canvas, refs: formulaRefs, borders: true);
    }
  }

  void _paintPane(
    Canvas canvas, {
    required Rect clip,
    required bool frozenRows,
    required bool frozenCols,
    required int r0,
    required int r1,
    required int c0,
    required int c1,
    required List<(FormulaRefSpan, Color)> formulaRefs,
    required SmlConditionalResolver? conditionalFormats,
  }) {
    if (clip.isEmpty || r1 <= r0 || c1 <= c0) return;
    canvas.save();
    canvas.clipRect(clip);
    if (editing || sheet.merges.isNotEmpty || (r1 - r0) * (c1 - c0) > 4096) {
      _paintCellRange(
        canvas,
        r0: r0,
        r1: r1,
        c0: c0,
        c1: c1,
        formulaRefs: formulaRefs,
        conditionalFormats: conditionalFormats,
      );
    } else {
      final key = (frozenRows, frozenCols);
      final pan = Offset(
        frozenCols ? 0 : (_rtl ? viewport.origin.dx : -viewport.origin.dx),
        frozenRows ? 0 : -viewport.origin.dy,
      );
      var cached = _panePictures[key];
      if (cached == null ||
          cached.scale != viewport.scale ||
          cached.size != size ||
          c0 < cached.firstColumn ||
          c1 > cached.endColumn) {
        cached?.dispose();
        final firstCol = frozenCols ? c0 : math.max(_fc, c0 - 2);
        final lastCol = frozenCols ? c1 : math.min(_excelCols, c1 + 2);
        cached = _panePictures[key] = _SheetPanePictures(
          firstColumn: firstCol,
          endColumn: lastCol,
          scale: viewport.scale,
          size: size,
        );
      }
      _paintPaneBands(
        canvas,
        cached,
        pan: pan,
        firstRow: r0,
        endRow: r1,
        frozenRows: frozenRows,
        conditionalFormats: conditionalFormats,
      );
    }
    canvas.restore();
  }

  void _paintPaneBands(
    Canvas canvas,
    _SheetPanePictures pane, {
    required Offset pan,
    required int firstRow,
    required int endRow,
    required bool frozenRows,
    required SmlConditionalResolver? conditionalFormats,
  }) {
    const rowsPerBand = 8;
    const layers = 3;
    final paneStart = frozenRows ? 0 : _fr;
    final paneEnd = frozenRows ? _fr : _excelRows;
    final first = firstRow ~/ rowsPerBand;
    final last = (endRow - 1) ~/ rowsPerBand;
    final warm = pane.bands.isEmpty ? 1 : 0;
    final warmFirst = math.max(paneStart ~/ rowsPerBand, first - warm);
    final warmLast = math.min((paneEnd - 1) ~/ rowsPerBand, last + warm);
    for (var band = warmFirst; band <= warmLast; band++) {
      pane.bands.putIfAbsent(band, () {
        final recorders = List.generate(layers, (_) => ui.PictureRecorder());
        _paintCellRange(
          Canvas(recorders[0]),
          r0: math.max(paneStart, band * rowsPerBand),
          r1: math.min(paneEnd, (band + 1) * rowsPerBand),
          c0: pane.firstColumn,
          c1: pane.endColumn,
          formulaRefs: const [],
          conditionalFormats: conditionalFormats,
          borderLayer: Canvas(recorders[1]),
          contentLayer: Canvas(recorders[2]),
        );
        return _SheetBandPictures(pan, [
          for (final recorder in recorders) recorder.endRecording(),
        ]);
      });
    }
    pane.bands.removeWhere((band, picture) {
      if (band >= first - 2 && band <= last + 2) return false;
      picture.dispose();
      return true;
    });
    // Preserve the pane's paint order across shared cell edges.
    for (var layer = 0; layer < layers; layer++) {
      for (var band = first; band <= last; band++) {
        final pictures = pane.bands[band]!;
        final delta = pan - pictures.pan;
        canvas.save();
        canvas.translate(delta.dx, delta.dy);
        canvas.drawPicture(pictures.layers[layer]);
        canvas.restore();
      }
    }
  }

  Size get _sheetContentSize {
    final scale = viewport.scale;
    if (_scrollContentScale == scale && _scrollContentSize != null) {
      return _scrollContentSize!;
    }
    _scrollContentScale = scale;
    return _scrollContentSize = SheetScrollExtent.contentSize(
      sheet: sheet,
      selection: selection,
      scale: viewport.scale,
      headW: _headW,
      headH: _headH,
      barH: _barH,
      scrollBar: _scrollBar,
    );
  }

  void _clampViewport() {
    viewport.clampTo(content: _sheetContentSize, view: size);
  }

  void _updateViewport(Offset origin, double scale) {
    _clampViewport();
    final zoomChanged = viewport.scale != scale;
    if (viewport.origin == origin && !zoomChanged) return;
    super.markNeedsPaint();
    if (onViewportChanged case final notify?) {
      notify(zoomChanged);
    } else {
      onChanged?.call();
    }
  }

  Offset _panViewport(Offset delta) {
    final origin = viewport.origin;
    final scale = viewport.scale;
    viewport.pan(delta);
    _updateViewport(origin, scale);
    return viewport.origin - origin;
  }

  SmlConditionalResolver? _conditionalFormatsForPaint() {
    if (sheet.paintedConditionalFormats.isEmpty) return null;
    final now = DateTime.now();
    final day = (now.year, now.month, now.day);
    if (_conditionalDay != day) {
      _conditionalDay = day;
      _conditionalResolver = null;
      _clearPanePictures();
    }
    return _conditionalResolver ??= SmlConditionalResolver(
      sheet: sheet,
      workbook: workbook,
      cacheLimit: 16384,
    );
  }

  int _lastVisibleCol(int firstCol) {
    final double limit = viewport.origin.dx + size.width + 8;
    var col = firstCol;
    while (col < _excelCols && _columnLeft(col) * viewport.scale < limit) {
      col++;
      if (col - firstCol > 80) {
        break;
      }
    }
    return col.clamp(firstCol + 1, _excelCols);
  }

  int _lastVisibleRow(int firstRow) {
    final double limit = viewport.origin.dy + size.height + 8;
    var row = firstRow;
    while (row < _excelRows && _rowTop(row) * viewport.scale < limit) {
      row++;
      if (row - firstRow > 120) {
        break;
      }
    }
    return row.clamp(firstRow + 1, _excelRows);
  }

  bool _handleFilterOrValidationTap(Offset local) {
    if (!config.allowsMutation) {
      return false;
    }
    final SmlCellRef? ref = _hitCell(local);
    if (ref == null) {
      return false;
    }
    if (_isFilterHeader(ref.col, ref.row) &&
        _filterArrowRect(ref.col, ref.row).inflate(2).contains(local)) {
      final SmlAutoFilter filter = sheet.autoFilter!;
      final int relative = ref.col - filter.range.minCol;
      final List<String> values = filter.uniqueValues(sheet, relative);
      if (values.isEmpty) {
        return true;
      }
      final Set<String> hidden = filter.hiddenValues.putIfAbsent(
        relative,
        () => <String>{},
      );
      if (hidden.isEmpty) {
        hidden.addAll(values.skip(1));
      } else {
        hidden.clear();
      }
      if (workbook case final book?) {
        FormulaEvaluator.recalculate(book);
        SheetChartData.refreshWorkbook(book);
      }
      return true;
    }
    final SmlDataValidation? rule = _listValidationAt(ref.col, ref.row);
    if (rule != null &&
        _validationArrowRect(ref.col, ref.row).inflate(2).contains(local)) {
      final List<String> items = rule.listItems;
      if (items.isEmpty) {
        return true;
      }
      final SmlCell cell = sheet.cell(ref);
      final int at = items.indexOf(cell.asString);
      final String next = items[(at + 1) % items.length];
      cell
        ..formula = null
        ..type = SmlCellType.string
        ..value = next;
      return true;
    }
    return false;
  }

  int? _hitFunctionAssist(Offset local) {
    final Rect? box = _functionListRect;
    if (box == null || functionSuggestions.isEmpty || !box.contains(local)) {
      return null;
    }
    const double rowH = 22;
    final int index = ((local.dy - box.top) / rowH).floor();
    if (index < 0 || index >= functionSuggestions.length) {
      return null;
    }
    return index;
  }

  void _paintFunctionAssist(Canvas canvas) {
    _functionListRect = null;
    if (!editing || functionSuggestions.isEmpty) {
      return;
    }
    const double rowH = 22;
    const double listW = 188;
    const double tipW = 248;
    final int visible = functionSuggestions.length < 8
        ? functionSuggestions.length
        : 8;
    final double listH = visible * rowH;
    final Rect edit = _displayRect(selection.focus.col, selection.focus.row);
    var left = edit.left;
    var top = edit.bottom + 2;
    if (top + listH > size.height - 4) {
      top = edit.top - listH - 2;
    }
    if (top < _barH + 2) {
      top = _barH + 2;
    }
    if (left + listW + 8 + tipW > size.width) {
      left = size.width - listW - tipW - 12;
    }
    if (left < 4) {
      left = 4;
    }
    final Rect list = Rect.fromLTWH(left, top, listW, listH);
    _functionListRect = list;
    canvas.drawRect(list, Paint()..color = _theme.pageBackground);
    canvas.drawRect(
      list,
      Paint()
        ..color = _theme.pageBorder
        ..style = PaintingStyle.stroke,
    );
    for (int i = 0; i < visible; i++) {
      final Rect row = Rect.fromLTWH(
        list.left,
        list.top + i * rowH,
        listW,
        rowH,
      );
      if (i == functionSuggestionIndex) {
        canvas.drawRect(row, Paint()..color = _theme.selectionFill);
      }
      final TextPainter name = PaintRunText.plain(
        text: functionSuggestions[i].name,
        fontSize: 11,
        color: i == functionSuggestionIndex
            ? _theme.focusRing
            : _theme.chromeText,
        themeFamily: _theme.fontFamily,
      )..layout(maxWidth: listW - 12);
      name.paint(
        canvas,
        Offset(row.left + 6, row.top + (rowH - name.height) / 2),
      );
    }
    final FormulaFnDoc tip =
        functionSuggestions[functionSuggestionIndex.clamp(
          0,
          functionSuggestions.length - 1,
        )];
    final Rect tipBox = Rect.fromLTWH(
      list.right + 6,
      list.top,
      tipW,
      listH < 88 ? 88 : listH,
    );
    canvas.drawRect(tipBox, Paint()..color = _theme.chromeFill);
    canvas.drawRect(
      tipBox,
      Paint()
        ..color = _theme.focusRing
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    final String body =
        '${tip.syntax}\n${tip.summary(functionTooltipArabic)}'
        '${tip.example.isEmpty ? '' : '\n${tip.example}'}';
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: body,
        style: TextStyle(
          color: _theme.chromeText,
          fontSize: 11,
          height: 1.25,
          fontFamily: _theme.fontFamily,
        ),
      ),
      textDirection: functionTooltipArabic
          ? TextDirection.rtl
          : TextDirection.ltr,
      maxLines: 8,
    )..layout(maxWidth: tipW - 12);
    painter.paint(canvas, Offset(tipBox.left + 6, tipBox.top + 6));
  }

  bool get _canPointRefs {
    if (!editing || onPointRef == null) {
      return false;
    }
    final String text = editText.trimLeft();
    return text.isEmpty || text.startsWith('=');
  }

  @override
  /// hitTestSelf API.
  bool hitTestSelf(Offset position) {
    _hoverLocal = position;
    return true;
  }

  @override
  /// performLayout API.
  void performLayout() {
    size = constraints.hasBoundedWidth && constraints.hasBoundedHeight
        ? constraints.constrain(constraints.biggest)
        : constraints.constrain(
            Size(colWidth * 16 + _headW, rowHeight * 40 + _headH + _barH),
          );
    viewport.extent = size;
  }

  @override
  /// detach API.
  void detach() {
    _scrollMotion.stop();
    _pan?.dispose();
    _pan = null;
    super.detach();
  }

  @override
  /// handleEvent API.
  void handleEvent(PointerEvent event, covariant BoxHitTestEntry entry) {
    if (event is PointerHoverEvent) {
      _hoverLocal = event.localPosition;
      return;
    }
    if (event is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(event, (
        PointerSignalEvent signal,
      ) {
        if (signal is! PointerScrollEvent) {
          return;
        }
        if (HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed) {
          _scrollMotion.stop();
          final origin = viewport.origin;
          final scale = viewport.scale;
          viewport.setScale(
            viewport.scale * (signal.scrollDelta.dy > 0 ? 0.9 : 1.1),
          );
          _updateViewport(origin, scale);
        } else {
          final raw = signal.scrollDelta;
          _scrollMotion.scroll(
            HardwareKeyboard.instance.isShiftPressed
                ? Offset(raw.dy, raw.dx)
                : raw,
            precise: signal.kind == ui.PointerDeviceKind.trackpad,
          );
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
      final bool zoomKeys =
          HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isMetaPressed;
      if (zoomKeys || (event.scale - _panZoomScale).abs() > 0.02) {
        _scrollMotion.stop();
        final origin = viewport.origin;
        final scale = viewport.scale;
        final double current = _panZoomScale == 0 ? 1 : _panZoomScale;
        viewport.setScale(viewport.scale * (event.scale / current));
        _panZoomScale = event.scale == 0 ? current : event.scale;
        _updateViewport(origin, scale);
      } else {
        final delta = -event.localPanDelta;
        _scrollMotion.panTrackpad(
          HardwareKeyboard.instance.isShiftPressed
              ? Offset(delta.dy, delta.dx)
              : delta,
          event.timeStamp,
        );
      }
      return;
    }
    if (event is PointerPanZoomEndEvent) {
      _scrollMotion.endTrackpad(event.timeStamp);
      _panZoomScale = 1;
      return;
    }
    if (event is PointerDownEvent || event is PointerScrollInertiaCancelEvent) {
      _scrollMotion.stop();
    }
    if (!config.allowsSelection) {
      return;
    }
    if (event is PointerDownEvent) {
      if (event.buttons == kSecondaryMouseButton) {
        _handleContext(event);
        return;
      }
      final _SheetInsertHit? insert = _sheetInsertHit(event.localPosition);
      if (insert != null && config.allowsMutation) {
        if (insert.column) {
          onInsertColAt?.call(insert.index);
        } else {
          onInsertRowAt?.call(insert.index);
        }
        markNeedsPaint();
        onChanged?.call();
        return;
      }
      if (_handleFilterOrValidationTap(event.localPosition)) {
        markNeedsPaint();
        onChanged?.call();
        return;
      }
      final int? functionHit = _hitFunctionAssist(event.localPosition);
      if (functionHit != null) {
        final DateTime now = DateTime.now();
        final bool doubleTap =
            _lastTap != null && now.difference(_lastTap!).inMilliseconds < 400;
        _lastTap = now;
        onHighlightFunction?.call(functionHit);
        if (doubleTap) {
          onApplyFunction?.call(functionHit);
        }
        markNeedsPaint();
        onChanged?.call();
        return;
      }
      _ensurePan();
      _pan!.addPointer(event);
      final String? bar = _hitScrollBar(event.localPosition);
      if (bar != null) {
        _scrollH = bar == 'h';
        _scrollV = bar == 'v';
        final origin = viewport.origin;
        _jumpScroll(event.localPosition);
        _updateViewport(origin, viewport.scale);
        return;
      }
      if (config.allowsMutation) {
        final int? resizeCol = _hitColResize(event.localPosition);
        if (resizeCol != null) {
          _resizeCol = resizeCol;
          _resizeRow = null;
          _resizeStart = sheet.columnWidth(resizeCol);
          _resizeAccum = 0;
          return;
        }
        final int? resizeRow = _hitRowResize(event.localPosition);
        if (resizeRow != null) {
          _resizeRow = resizeRow;
          _resizeCol = null;
          _resizeStart = sheet.rowHeightAt(resizeRow);
          _resizeAccum = 0;
          return;
        }
      }
      final int? handleHit = _hitDrawingHandle(event.localPosition);
      final int? drawingIndex =
          _hitDrawing(event.localPosition) ??
          (handleHit != null ? selectedDrawingIndex : null);
      if (drawingIndex != null) {
        if (editing) {
          onCommitEdit?.call();
        }
        final DateTime now = DateTime.now();
        final bool doubleTap =
            _lastTap != null && now.difference(_lastTap!).inMilliseconds < 400;
        _lastTap = now;
        selectedDrawingIndex = drawingIndex;
        onSelectDrawing?.call(drawingIndex);
        if (doubleTap && config.allowsMutation) {
          onActivateDrawing?.call();
        } else if (config.allowsMutation) {
          _drawingHandle = _hitDrawingHandle(event.localPosition);
          _drawingMove = _drawingHandle == null;
          onBeginDrawingTransform?.call();
        }
        markNeedsPaint();
        onChanged?.call();
        return;
      }
      onSelectDrawing?.call(null);
      final SmlCellRef? ref = _hitCell(event.localPosition);
      if (ref == null) {
        return;
      }
      if (_isRowHeader(event.localPosition)) {
        if (_canPointRefs) {
          onPointRef?.call(
            ref,
            extend: HardwareKeyboard.instance.isShiftPressed,
          );
        } else {
          if (editing) {
            onCommitEdit?.call();
          }
          _headerDrag = _HeaderDrag.rows;
          if (HardwareKeyboard.instance.isShiftPressed) {
            selection.extendRowsTo(ref.row);
          } else {
            selection.selectRow(ref.row);
          }
        }
      } else if (event.localPosition.dy < _barH + _headH &&
          event.localPosition.dy >= _barH &&
          config.showGridHeaders) {
        if (_canPointRefs) {
          onPointRef?.call(
            ref,
            extend: HardwareKeyboard.instance.isShiftPressed,
          );
        } else {
          if (editing) {
            onCommitEdit?.call();
          }
          _headerDrag = _HeaderDrag.columns;
          if (HardwareKeyboard.instance.isShiftPressed) {
            selection.extendColumnsTo(ref.col);
          } else {
            selection.selectColumn(ref.col);
          }
        }
      } else if (HardwareKeyboard.instance.isShiftPressed) {
        if (_canPointRefs) {
          onPointRef?.call(ref, extend: true);
        } else {
          if (editing) {
            onCommitEdit?.call();
          }
          _selectHit(ref, extend: true);
        }
      } else {
        final DateTime now = DateTime.now();
        final bool doubleTap =
            _lastTap != null && now.difference(_lastTap!).inMilliseconds < 400;
        _lastTap = now;
        if (editing && _isEditCell(ref.col, ref.row, sheet.mergeAtRef(ref))) {
          onPlaceEditCaret?.call(_hitEditIndex(event.localPosition, ref));
        } else if (_canPointRefs) {
          onPointRef?.call(ref, extend: false);
        } else {
          if (editing) {
            onCommitEdit?.call();
          }
          _headerDrag = _HeaderDrag.none;
          _selectHit(ref, extend: false);
          if (doubleTap && config.allowsMutation) {
            onActivate?.call();
          }
        }
      }
      markNeedsPaint();
      onChanged?.call();
    }
  }

  void _ensurePan() {
    _pan ??= PanGestureRecognizer(debugOwner: this)
      ..onUpdate = (DragUpdateDetails details) {
        if (_resizeCol != null) {
          final double dx = _rtl ? -details.delta.dx : details.delta.dx;
          _resizeAccum += dx;
          onResizeColumn?.call(
            _resizeCol!,
            _resizeStart + _resizeAccum / viewport.scale,
          );
          markNeedsPaint();
          onChanged?.call();
          return;
        }
        if (_resizeRow != null) {
          _resizeAccum += details.delta.dy;
          onResizeRow?.call(
            _resizeRow!,
            _resizeStart + _resizeAccum / viewport.scale,
          );
          markNeedsPaint();
          onChanged?.call();
          return;
        }
        if (_scrollH || _scrollV) {
          final origin = viewport.origin;
          _dragScroll(details.delta);
          _updateViewport(origin, viewport.scale);
          return;
        }
        if (_drawingHandle != null && selectedDrawingIndex != null) {
          _resizeDrawing(details.delta);
          markNeedsPaint();
          onChanged?.call();
          return;
        }
        if (_drawingMove && selectedDrawingIndex != null) {
          onMoveDrawing?.call(
            details.delta.dx / viewport.scale,
            details.delta.dy / viewport.scale,
          );
          markNeedsPaint();
          onChanged?.call();
          return;
        }
        final SmlCellRef? ref = _hitCell(details.localPosition);
        if (ref == null) {
          return;
        }
        if (_canPointRefs) {
          onPointRef?.call(ref, extend: true);
          markNeedsPaint();
          onChanged?.call();
          return;
        }
        if (editing) {
          return;
        }
        switch (_headerDrag) {
          case _HeaderDrag.rows:
            selection.extendRowsTo(ref.row);
          case _HeaderDrag.columns:
            selection.extendColumnsTo(ref.col);
          case _HeaderDrag.none:
            if (selection.isFullRowSelection) {
              selection.extendRowsTo(ref.row);
            } else if (selection.isFullColumnSelection) {
              selection.extendColumnsTo(ref.col);
            } else {
              _selectHit(ref, extend: true);
            }
        }
        markNeedsPaint();
        onChanged?.call();
      }
      ..onEnd = (DragEndDetails details) {
        _finishResize();
      }
      ..onCancel = () {
        _finishResize();
      };
  }

  void _finishResize() {
    if (_drawingHandle != null || _drawingMove) {
      _drawingHandle = null;
      _drawingMove = false;
      onCommitDrawingTransform?.call();
    }
    _scrollH = false;
    _scrollV = false;
    _headerDrag = _HeaderDrag.none;
    if (_resizeCol == null && _resizeRow == null) {
      return;
    }
    _resizeCol = null;
    _resizeRow = null;
    _resizeAccum = 0;
    onCommitResize?.call();
    markNeedsPaint();
    onChanged?.call();
  }

  double _colLeft(int col) {
    if (_rtl) {
      final double base =
          size.width - _headW - _columnLeft(col + 1) * viewport.scale;
      return col < _fc ? base : base + viewport.origin.dx;
    }
    final double base = _headW + _columnLeft(col) * viewport.scale;
    return col < _fc ? base : base - viewport.origin.dx;
  }

  double _rowTopY(int row) {
    final double base = _barH + _headH + _rowTop(row) * viewport.scale;
    return row < _fr ? base : base - viewport.origin.dy;
  }

  bool _isRowHeader(Offset local) {
    return config.showGridHeaders &&
        (_rtl ? local.dx >= size.width - _headW : local.dx < _headW);
  }

  bool _isColHeader(Offset local) {
    return config.showGridHeaders &&
        local.dy >= _barH &&
        local.dy < _barH + _headH &&
        !_isRowHeader(local);
  }

  int? _hitColResize(Offset local) {
    if (!_isColHeader(local)) {
      return null;
    }
    final SmlCellRef? ref = _hitCell(local);
    if (ref == null) {
      return null;
    }
    final Rect cell = _cellRect(ref.col, 0);
    final double trailing = _rtl ? cell.left : cell.right;
    if ((local.dx - trailing).abs() <= _resizeSlop) {
      return ref.col;
    }
    final double leading = _rtl ? cell.right : cell.left;
    if ((local.dx - leading).abs() <= _resizeSlop && ref.col > 0) {
      return ref.col - 1;
    }
    return null;
  }

  int? _hitRowResize(Offset local) {
    if (!_isRowHeader(local) || local.dy < _barH + _headH) {
      return null;
    }
    final SmlCellRef? ref = _hitCell(local);
    if (ref == null) {
      return null;
    }
    final Rect cell = _cellRect(0, ref.row);
    if ((local.dy - cell.bottom).abs() <= _resizeSlop) {
      return ref.row;
    }
    if ((local.dy - cell.top).abs() <= _resizeSlop && ref.row > 0) {
      return ref.row - 1;
    }
    return null;
  }

  void _handleContext(PointerDownEvent event) {
    final SmlCellRef? ref = _hitCell(event.localPosition);
    OfficeContextKind kind = OfficeContextKind.sheetCell;
    if (ref != null) {
      if (_isRowHeader(event.localPosition)) {
        kind = OfficeContextKind.sheetRowHeader;
      } else if (_isColHeader(event.localPosition)) {
        kind = OfficeContextKind.sheetColHeader;
      }
    }
    onContextMenu?.call(
      OfficeContextHit(
        kind: kind,
        globalPosition: event.position,
        cell: ref ?? selection.focus,
      ),
    );
  }

  _SheetInsertHit? _sheetInsertHit(Offset local) {
    final nearColumnHandle = (local.dy - (_barH + 2)).abs() <= 8;
    final rowHandleX = _rtl ? _rowHeadLeft + _headW + 8 : _rowHeadLeft - 2;
    if (!nearColumnHandle && (local.dx - rowHandleX).abs() > 8) return null;
    for (final _SheetInsertHit hit in _sheetInsertHits()) {
      if (hit.button.inflate(2).contains(local)) {
        return hit;
      }
    }
    return null;
  }

  List<_SheetInsertHit> _sheetInsertHits() {
    if (!config.showGridHeaders || !config.allowsMutation) {
      return const <_SheetInsertHit>[];
    }
    final int firstCol = _columnAt(viewport.origin.dx / viewport.scale);
    final int firstRow = _rowAt(viewport.origin.dy / viewport.scale);
    final int lastCol = _lastVisibleCol(firstCol);
    final int lastRow = _lastVisibleRow(firstRow);
    final List<_SheetInsertHit> hits = <_SheetInsertHit>[];
    for (int c = firstCol; c <= lastCol; c++) {
      final Rect cell = _cellRect(c, 0);
      final double x = _rtl ? cell.left : cell.right;
      hits.add(
        _SheetInsertHit(
          column: true,
          index: c + 1,
          button: Rect.fromCircle(center: Offset(x, _barH + 2), radius: 6),
        ),
      );
    }
    for (int r = firstRow; r <= lastRow; r++) {
      final Rect cell = _cellRect(0, r);
      final double x = _rtl ? _rowHeadLeft + _headW + 8 : _rowHeadLeft - 2;
      hits.add(
        _SheetInsertHit(
          column: false,
          index: r + 1,
          button: Rect.fromCircle(center: Offset(x, cell.bottom), radius: 6),
        ),
      );
    }
    return hits;
  }

  void _paintSheetInsertHandles(Canvas canvas) {
    final Offset? hover = _hoverLocal;
    if (hover == null) {
      return;
    }
    final _SheetInsertHit? hot = _sheetInsertHit(hover);
    final bool showCols = _isColHeader(hover) || (hot != null && hot.column);
    final bool showRows = _isRowHeader(hover) || (hot != null && !hot.column);
    if (!showCols && !showRows) {
      return;
    }
    for (final _SheetInsertHit hit in _sheetInsertHits()) {
      if (hit.column && !showCols) {
        continue;
      }
      if (!hit.column && !showRows) {
        continue;
      }
      final bool active =
          hot != null && hot.column == hit.column && hot.index == hit.index;
      canvas.drawCircle(
        hit.button.center,
        hit.button.width / 2,
        Paint()
          ..color = active ? const Color(0xFF2E75B6) : const Color(0xFFFFFFFF),
      );
      canvas.drawCircle(
        hit.button.center,
        hit.button.width / 2,
        Paint()
          ..color = const Color(0xFF2E75B6)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1,
      );
      final Paint plus = Paint()
        ..color = active ? const Color(0xFFFFFFFF) : const Color(0xFF2E75B6)
        ..strokeWidth = 1.3
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
        Offset(hit.button.center.dx - 2.8, hit.button.center.dy),
        Offset(hit.button.center.dx + 2.8, hit.button.center.dy),
        plus,
      );
      canvas.drawLine(
        Offset(hit.button.center.dx, hit.button.center.dy - 2.8),
        Offset(hit.button.center.dx, hit.button.center.dy + 2.8),
        plus,
      );
    }
  }

  Rect _cellRect(int col, int row) {
    return Rect.fromLTWH(
      _colLeft(col),
      _rowTopY(row),
      _colWAt(col),
      _rowHAt(row),
    );
  }

  bool _mergePaintOrigin(SmlMerge merge, int c, int r, int c0, int r0) {
    final int visC = merge.c0 < c0 ? c0 : merge.c0;
    final int visR = merge.r0 < r0 ? r0 : merge.r0;
    return c == visC && r == visR;
  }

  Rect _fullMergeRect(SmlMerge merge) {
    return _cellRect(
      merge.c0,
      merge.r0,
    ).expandToInclude(_cellRect(merge.c1, merge.r1));
  }

  bool _isFillMark(String label) {
    if (label.isEmpty) {
      return false;
    }
    for (int i = 0; i < label.length; i++) {
      final int u = label.codeUnitAt(i);
      if (u != 0x2588 && u != 0x2589 && u != 0x258A && u != 0x25A0) {
        return false;
      }
    }
    return true;
  }

  bool _mergeSelected(SmlMerge merge) {
    for (int r = merge.r0; r <= merge.r1; r++) {
      for (int c = merge.c0; c <= merge.c1; c++) {
        if (selection.contains(SmlCellRef(c, r))) {
          return true;
        }
      }
    }
    return false;
  }

  bool _isEditCell(int c, int r, SmlMerge? merge) {
    if (merge != null) {
      return merge.contains(selection.focus.col, selection.focus.row);
    }
    return selection.focus.col == c && selection.focus.row == r;
  }

  void _selectHit(SmlCellRef ref, {required bool extend}) {
    final SmlMerge? merge = sheet.mergeAtRef(ref);
    if (extend) {
      if (merge == null) {
        selection.extendTo(ref);
        return;
      }
      final bool preferMax =
          ref.col >= selection.anchor.col && ref.row >= selection.anchor.row;
      selection.extendTo(
        preferMax ? SmlCellRef(merge.c1, merge.r1) : merge.origin,
      );
      return;
    }
    if (merge == null) {
      selection.selectCell(ref);
      return;
    }
    selection.selectCell(merge.origin);
  }

  double _cellTextSize(SmlCell? cell) =>
      (cell?.fontSize ?? 11) * 4 / 3 * viewport.scale;

  Rect _indentedTextRect(Rect rect, SmlCell? cell) {
    final align = cell?.horizontalAlign;
    if (align != SmlHAlign.left && align != SmlHAlign.right) return rect;
    final styles = workbook?.styles;
    final level = styles?.indentationAt(cell!.styleIndex) ?? 0;
    if (level == 0) return rect;
    final normal = styles?.normalFont;
    final metrics = normal == null
        ? null
        : OfficeHostFonts.paintMetrics(
            normal.family,
            normal.sizePoints,
            codePoint: 0x20,
            weight: normal.bold ? 700 : 400,
            italic: normal.italic,
          );
    final space = metrics?.characterWidth(0x20) ?? 3;
    final inset = math.min(rect.width, 4 * level * space * viewport.scale);
    return Rect.fromLTRB(
      rect.left + (align == SmlHAlign.left ? inset : 0),
      rect.top,
      rect.right - (align == SmlHAlign.right ? inset : 0),
      rect.bottom,
    );
  }

  int _hitEditIndex(Offset local, SmlCellRef ref) {
    final origin = sheet.mergeAtRef(ref)?.origin ?? ref;
    final cell = sheet.cellOrNull(origin);
    final rect = _indentedTextRect(_displayRect(ref.col, ref.row), cell);
    final alignment = cell?.horizontalAlign ?? SmlHAlign.general;
    final width = rect.width - 4;
    if (width <= 0) return 0;
    final painter = _textPainter(
      editText,
      colored: true,
      horizontal: alignment,
      bold: cell?.fontBold ?? false,
      fontSize: _cellTextSize(cell),
      fontFamily: cell?.fontFamily,
      wrap:
          cell?.wrapText ??
          workbook?.styles?.wrapAt(cell?.styleIndex ?? 0) ??
          false,
    )..layout(maxWidth: width);
    try {
      final offset = _cellTextOffset(
        rect,
        painter,
        editText,
        alignment,
        vertical: workbook?.styles?.verticalAlignAt(cell?.styleIndex ?? 0),
        editing: true,
      );
      return PaintRunText.hitIndex(painter, local - offset, editText.length);
    } finally {
      painter.dispose();
    }
  }

  Rect _displayRect(int col, int row) {
    final SmlMerge? merge = sheet.mergeAt(col, row);
    return merge == null ? _cellRect(col, row) : _fullMergeRect(merge);
  }

  (int c0, int c1, int r0, int r1) _selectionBounds() {
    var c0 = selection.anchor.col < selection.focus.col
        ? selection.anchor.col
        : selection.focus.col;
    var c1 = selection.anchor.col > selection.focus.col
        ? selection.anchor.col
        : selection.focus.col;
    var r0 = selection.anchor.row < selection.focus.row
        ? selection.anchor.row
        : selection.focus.row;
    var r1 = selection.anchor.row > selection.focus.row
        ? selection.anchor.row
        : selection.focus.row;
    for (final SmlMerge merge in sheet.merges) {
      if (c1 < merge.c0 || c0 > merge.c1 || r1 < merge.r0 || r0 > merge.r1) {
        continue;
      }
      if (merge.c0 < c0) {
        c0 = merge.c0;
      }
      if (merge.c1 > c1) {
        c1 = merge.c1;
      }
      if (merge.r0 < r0) {
        r0 = merge.r0;
      }
      if (merge.r1 > r1) {
        r1 = merge.r1;
      }
    }
    return (c0, c1, r0, r1);
  }

  Color? _rgbColor(String? hex) {
    final String rgb = SmlStyleSheet.normalizeRgb(hex ?? '');
    if (rgb.isEmpty) {
      return null;
    }
    return Color(0xFF000000 | int.parse(rgb, radix: 16));
  }

  TextPainter _textPainter(
    String text, {
    required bool colored,
    SmlHAlign horizontal = SmlHAlign.general,
    Color? color,
    bool bold = false,
    double fontSize = 11,
    String? fontFamily,
    bool wrap = false,
  }) {
    final bool rtl = _rtl || PaintRunText.looksRtl(text);
    final TextAlign align = switch (horizontal) {
      SmlHAlign.center => TextAlign.center,
      SmlHAlign.right => TextAlign.right,
      SmlHAlign.left => TextAlign.left,
      SmlHAlign.general => rtl ? TextAlign.right : TextAlign.left,
    };
    final Color ink =
        color ??
        _theme.resolveDocumentColor(
          _theme.adaptDocumentColors
              ? const Color(0xFF222222)
              : _theme.chromeText,
        );
    final family = fontFamily?.isNotEmpty == true
        ? fontFamily
        : _theme.fontFamily;
    if (colored && FormulaRefScanner.scan(text).isNotEmpty) {
      return TextPainter(
        text: FormulaRefStyle.textSpan(
          text,
          baseColor: ink,
          fontSize: fontSize,
          fontFamily: PaintRunText.familyFor(text: text, themeFamily: family),
          fontFamilyFallback: PaintRunText.fallbacksFor(text),
        ),
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        textAlign: align,
        maxLines: wrap || text.contains('\n') ? null : 1,
      );
    }
    return PaintRunText.plain(
      text: text,
      fontSize: fontSize,
      color: ink,
      themeFamily: family,
      align: align,
      bold: bold,
      maxLines: wrap || text.contains('\n') ? null : 1,
    );
  }

  Rect _rangeRect(SmlRange range) {
    final int c0 = range.start.col < range.end.col
        ? range.start.col
        : range.end.col;
    final int c1 = range.start.col > range.end.col
        ? range.start.col
        : range.end.col;
    final int r0 = range.start.row < range.end.row
        ? range.start.row
        : range.end.row;
    final int r1 = range.start.row > range.end.row
        ? range.start.row
        : range.end.row;
    return _cellRect(c0, r0).expandToInclude(_cellRect(c1, r1));
  }

  void _paintFormulaRefs(
    Canvas canvas, {
    required List<(FormulaRefSpan, Color)> refs,
    required bool borders,
  }) {
    for (final (FormulaRefSpan span, Color color) in refs) {
      if (!span.onSheet(sheet.name)) {
        continue;
      }
      final Rect box = _rangeRect(span.range);
      if (borders) {
        canvas.drawRect(
          box.deflate(0.6),
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      } else {
        canvas.drawRect(box, Paint()..color = color.withValues(alpha: 0.16));
      }
    }
  }

  Color? _tableBand(int col, int row) {
    for (final SmlTable table in sheet.tables) {
      if (!table.bandedRows || !table.range.contains(col, row)) {
        continue;
      }
      if (table.headerRow && row == table.range.minRow) {
        return const Color(0xFFD6DCE4);
      }
      if ((row - table.range.minRow).isEven) {
        return const Color(0xFFF2F2F2);
      }
    }
    return null;
  }

  Rect _filterArrowRect(int col, int row) {
    final Rect cell = _cellRect(col, row);
    return Rect.fromLTWH(cell.right - 14, cell.top + 2, 12, 12);
  }

  Rect _validationArrowRect(int col, int row) {
    final Rect cell = _cellRect(col, row);
    return Rect.fromLTWH(cell.right - 14, cell.bottom - 14, 12, 12);
  }

  bool _isFilterHeader(int col, int row) {
    final SmlAutoFilter? filter = sheet.autoFilter;
    return filter != null &&
        row == filter.range.minRow &&
        col >= filter.range.minCol &&
        col <= filter.range.maxCol;
  }

  SmlDataValidation? _listValidationAt(int col, int row) {
    for (final SmlDataValidation rule in sheet.validations) {
      if (rule.kind == SmlValidationKind.list &&
          rule.range.contains(col, row)) {
        return rule;
      }
    }
    return null;
  }

  void _paintCellChrome(Canvas canvas, Rect cell, int col, int row) {
    final key = (col, row);
    if (sheet.comments.isNotEmpty &&
        (_commentCoordinates ??= {
          for (final comment in sheet.comments)
            (comment.ref.col, comment.ref.row),
        }).contains(key)) {
      final Path mark = Path()
        ..moveTo(cell.right - 8, cell.top)
        ..lineTo(cell.right, cell.top)
        ..lineTo(cell.right, cell.top + 8)
        ..close();
      canvas.drawPath(mark, Paint()..color = const Color(0xFFE67E22));
    }
    if (_isFilterHeader(col, row)) {
      final Rect arrow = _filterArrowRect(col, row);
      final Path chevron = Path()
        ..moveTo(arrow.left + 2, arrow.top + 3)
        ..lineTo(arrow.center.dx, arrow.bottom - 3)
        ..lineTo(arrow.right - 2, arrow.top + 3);
      canvas.drawPath(
        chevron,
        Paint()
          ..color = const Color(0xFF217346)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
    }
    if (sheet.sparklines.isNotEmpty) {
      final byCell = _sparklinesByCell ??= {
        for (final spark in sheet.sparklines.reversed)
          (spark.anchor.col, spark.anchor.row): spark,
      };
      if (byCell[key] case final spark?) _paintSparkline(canvas, cell, spark);
    }
    if (_listValidationAt(col, row) != null) {
      final Rect arrow = _validationArrowRect(col, row);
      canvas.drawRect(arrow, Paint()..color = const Color(0xFFE8E8E8));
      canvas.drawRect(
        arrow,
        Paint()
          ..color = const Color(0xFF666666)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
      canvas.drawPath(
        Path()
          ..moveTo(arrow.left + 2, arrow.top + 4)
          ..lineTo(arrow.center.dx, arrow.bottom - 3)
          ..lineTo(arrow.right - 2, arrow.top + 4),
        Paint()..color = const Color(0xFF333333),
      );
    }
  }

  void _paintGridHeader(
    Canvas canvas,
    Rect rect,
    int index, {
    required bool column,
    required bool selected,
  }) {
    final key = (
      column,
      index,
      rect.width,
      _theme.headerText,
      _theme.fontFamily,
    );
    var paragraph = _headerLabels[key];
    if (paragraph == null) {
      if (_headerLabels.length >= 256) {
        _headerLabels.remove(_headerLabels.keys.first)!.dispose();
      }
      final a1 = column ? SmlCellRef(index, 0).a1 : '';
      final label = column ? a1.substring(0, a1.length - 1) : '${index + 1}';
      paragraph = _headerLabels[key] = OfficeChrome.layoutSheetHeaderLabel(
        label,
        rect.width,
        _theme.headerText,
        _theme.fontFamily,
      );
    }
    OfficeChrome.paintSheetHeader(
      canvas,
      rect: rect,
      label: '',
      theme: _theme,
      selected: selected,
      preparedLabel: paragraph,
    );
  }

  void _paintFormulaBar(Canvas canvas, List<(FormulaRefSpan, Color)> refs) {
    void paintOn(Canvas target) => OfficeChrome.paintFormulaBar(
      target,
      size,
      formulaBar,
      nameBox: nameBox,
      theme: _theme,
      fontFamily: _theme.fontFamily,
      rtl: _rtl,
      highlights: [
        for (final (span, color) in refs) (span.start, span.end, color),
      ],
    );
    if (editing) {
      paintOn(canvas);
      return;
    }
    if (_formulaBarPicture == null || _formulaBarWidth != size.width) {
      _clearFormulaBarPicture();
      final recorder = ui.PictureRecorder();
      paintOn(Canvas(recorder));
      _formulaBarPicture = recorder.endRecording();
      _formulaBarWidth = size.width;
    }
    canvas.drawPicture(_formulaBarPicture!);
  }

  void _paintSparkline(Canvas canvas, Rect cell, SmlSparkline spark) {
    final List<double> values = spark.samples(sheet);
    if (values.isEmpty) {
      return;
    }
    var min = values.first;
    var max = values.first;
    for (final double n in values) {
      if (n < min) {
        min = n;
      }
      if (n > max) {
        max = n;
      }
    }
    final double span = (max - min).abs() < 1e-9 ? 1 : max - min;
    final double left = cell.left + 3;
    final double right = cell.right - 3;
    final double top = cell.top + 3;
    final double bottom = cell.bottom - 3;
    final double width = (right - left).clamp(1, cell.width);
    if (spark.kind == SmlSparklineKind.column) {
      final double barW = width / values.length;
      for (int i = 0; i < values.length; i++) {
        final double h = ((values[i] - min) / span) * (bottom - top);
        canvas.drawRect(
          Rect.fromLTWH(left + i * barW, bottom - h, barW - 1, h),
          Paint()..color = const Color(0xFF217346),
        );
      }
      return;
    }
    final Path path = Path();
    for (int i = 0; i < values.length; i++) {
      final double x =
          left + width * (values.length == 1 ? 0 : i / (values.length - 1));
      final double y = bottom - ((values[i] - min) / span) * (bottom - top);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xFF217346)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
  }

  Offset _cellTextOffset(
    Rect cell,
    TextPainter painter,
    String label,
    SmlHAlign alignment, {
    SmlVAlign? vertical,
    bool editing = false,
  }) {
    final rtl = _rtl || PaintRunText.looksRtl(label);
    final double x = switch (alignment) {
      SmlHAlign.center => cell.left + (cell.width - painter.width) / 2,
      SmlHAlign.right => cell.right - 2 - painter.width,
      SmlHAlign.left => cell.left + 2,
      SmlHAlign.general => rtl ? cell.right - 2 - painter.width : cell.left + 2,
    };
    final slack = cell.height - painter.height;
    var y =
        cell.top +
        switch (vertical) {
          SmlVAlign.top => 1,
          SmlVAlign.bottom => slack - 1,
          SmlVAlign.center || null => slack / 2,
        };
    if (painter.height > cell.height &&
        painter.computeLineMetrics().length > 1) {
      y = cell.top + 1;
      if (editing) {
        final caret = painter.getOffsetForCaret(
          TextPosition(offset: editCaret),
          Rect.zero,
        );
        final line = painter.getFullHeightForCaret(
          TextPosition(offset: editCaret),
          Rect.zero,
        );
        y -= (caret.dy + line - cell.height + 2).clamp(0.0, painter.height);
      }
    }
    return Offset(x, y);
  }

  TextPainter _layoutCellText(
    _CellTextLayout key, {
    required bool editing,
    required bool retain,
  }) {
    if (retain) {
      final cached = _cellTextPainters.remove(key);
      if (cached != null) return _cellTextPainters[key] = cached;
    }
    final painter = _textPainter(
      key.label,
      colored: editing,
      horizontal: key.align,
      color: key.ink,
      bold: key.bold,
      fontSize: key.fontSize,
      fontFamily: key.fontFamily,
      wrap: key.wrap,
    )..layout(maxWidth: key.maxWidth);
    if (retain) {
      if (_cellTextPainters.length >= 1024) {
        _cellTextPainters.remove(_cellTextPainters.keys.first)!.dispose();
      }
      _cellTextPainters[key] = painter;
    }
    return painter;
  }

  void _clearCellTextPainters() {
    for (final painter in _cellTextPainters.values) {
      painter.dispose();
    }
    _cellTextPainters.clear();
  }

  void _paintCellText(
    Canvas canvas,
    Rect cell,
    String label, {
    required bool isEdit,
    SmlHAlign align = SmlHAlign.general,
    SmlVAlign? vertical,
    Color? color,
    Color? background,
    Rect? dataBarRect,
    Color? dataBarBackground,
    bool bold = false,
    double fontSize = 11,
    String? fontFamily,
    bool wrap = false,
  }) {
    canvas.save();
    canvas.clipRect(cell);
    final double maxW = cell.width - 4;
    if (maxW <= 0) {
      canvas.restore();
      return;
    }
    final Color authored =
        color ??
        (_theme.adaptDocumentColors
            ? const Color(0xFF222222)
            : _theme.chromeText);
    final Color ink = _theme.resolveDocumentColor(
      authored,
      background: background,
    );
    final retain = !isEdit && label.length <= 512;
    _CellTextLayout textLayout(Color ink) => (
      label: label,
      align: align,
      ink: ink,
      bold: bold,
      fontSize: fontSize,
      fontFamily: fontFamily?.isNotEmpty == true
          ? fontFamily
          : _theme.fontFamily,
      rtl: _rtl,
      wrap: wrap,
      maxWidth: maxW,
    );
    final painter = _layoutCellText(
      textLayout(ink),
      editing: isEdit,
      retain: retain,
    );
    final textOffset = _cellTextOffset(
      cell,
      painter,
      label,
      align,
      vertical: vertical,
      editing: isEdit,
    );
    if (isEdit) {
      final int start = editBase < editCaret ? editBase : editCaret;
      final int end = editBase > editCaret ? editBase : editCaret;
      if (start != end) {
        for (final box in painter.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
        )) {
          canvas.drawRect(
            box.toRect().shift(textOffset),
            Paint()..color = _theme.selectionFill,
          );
        }
      }
    }
    final Color barInk = dataBarBackground == null
        ? ink
        : _theme.resolveDocumentColor(authored, background: dataBarBackground);
    if (dataBarRect != null && barInk != ink) {
      // A conditional data bar may cover only part of a label. Clip the two
      // ink colours instead of repainting antialiased glyphs over one another.
      canvas.save();
      canvas.clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(cell)
          ..addRect(dataBarRect.intersect(cell)),
      );
      painter.paint(canvas, textOffset);
      canvas.restore();
      final barPainter = _layoutCellText(
        textLayout(barInk),
        editing: isEdit,
        retain: retain,
      );
      canvas.save();
      canvas.clipRect(dataBarRect);
      barPainter.paint(canvas, textOffset);
      canvas.restore();
      if (!retain) barPainter.dispose();
    } else {
      painter.paint(canvas, textOffset);
    }
    if (isEdit && config.showsCaret && hasFocus) {
      final position = TextPosition(offset: editCaret);
      final height = painter.getFullHeightForCaret(position, Rect.zero);
      final caretH = height < 2 ? fontSize * 1.25 : height;
      final caret = painter.getOffsetForCaret(position, Rect.zero) + textOffset;
      CaretEngine.paintFlagged(
        canvas,
        stem: Rect.fromLTWH(caret.dx, caret.dy, 1.0, caretH),
        color: _theme.caret,
        rtl:
            _rtl ||
            config.textDirection == TextDirection.rtl ||
            PaintRunText.looksRtl(label),
      );
    }
    if (!retain) painter.dispose();
    canvas.restore();
  }

  Rect _drawingRect(SmlDrawing drawing) {
    return Rect.fromLTWH(
      _colLeft(drawing.col) + drawing.offsetX * viewport.scale,
      _rowTopY(drawing.row) + drawing.offsetY * viewport.scale,
      drawing.visual.width * viewport.scale,
      drawing.visual.height * viewport.scale,
    );
  }

  _DrawingPane _drawingPane(SmlDrawing drawing) =>
      (drawing.row < _fr, drawing.col < _fc);

  Map<_DrawingPane, _SheetDrawingIndex> _indexSheetDrawings() {
    final panes = <_DrawingPane, _SheetDrawingIndex>{};
    for (var i = 0; i < sheet.drawings.length; i++) {
      final drawing = sheet.drawings[i];
      final pane = panes.putIfAbsent(
        _drawingPane(drawing),
        _SheetDrawingIndex.new,
      );
      final top = _rowTop(drawing.row) + drawing.offsetY;
      final bottom = top + drawing.visual.height;
      if (top.isFinite &&
          bottom.isFinite &&
          bottom > top &&
          PaintOfficeVisual.hasBoundedPicturePaint(drawing.visual)) {
        pane.pictures.add((index: i, top: top, bottom: bottom));
      } else {
        pane.otherDrawings.add(i);
      }
    }
    for (final pane in panes.values) {
      pane.prepare();
    }
    return panes;
  }

  void _paintSheetDrawings(Canvas canvas) {
    if (sheet.drawings.isEmpty) return;
    final panes = _drawingIndices ??= _indexSheetDrawings();
    final selectedIndex = config.allowsSelection ? selectedDrawingIndex : null;
    final selectedPane =
        selectedIndex != null &&
            selectedIndex >= 0 &&
            selectedIndex < sheet.drawings.length
        ? _drawingPane(sheet.drawings[selectedIndex])
        : null;
    void paintPane(Rect clip, _DrawingPane key) {
      final pane = panes[key];
      if (pane == null || clip.width <= 0 || clip.height <= 0) {
        return;
      }
      final scrollY = key.$1 ? 0.0 : viewport.origin.dy;
      final shift = scrollY - _barH - _headH;
      const overscan = PaintOfficeVisual.pictureOverscan;
      final indices = pane.visible(
        (clip.top + shift - overscan) / viewport.scale,
        (clip.bottom + shift + overscan) / viewport.scale,
      );
      if (selectedPane == key && !indices.contains(selectedIndex)) {
        indices.add(selectedIndex!);
      }
      if (indices.isEmpty) return;
      // Worksheet order determines which drawing appears on top.
      indices.sort();
      canvas.save();
      canvas.clipRect(clip);
      for (final i in indices) {
        final SmlDrawing drawing = sheet.drawings[i];
        final Rect box = _drawingRect(drawing);
        final selected = selectedIndex == i;
        if (!selected &&
            PaintOfficeVisual.pictureOutsideViewport(
              drawing.visual,
              box,
              clip,
            )) {
          continue;
        }
        PaintOfficeVisual.paint(
          canvas,
          box,
          drawing.visual,
          fontFamily: _theme.fontFamily ?? PaintRunText.fontFallbacks.first,
          images: _images,
          onImageReady: super.markNeedsPaint,
        );
        if (selected) {
          TransformHandles(box).paint(
            canvas,
            strokeColor: _theme.focusRing,
            fillColor: _theme.handleFill,
            showRotate: false,
          );
        }
      }
      canvas.restore();
    }

    paintPane(_unfrozenRect, (false, false));
    if (_fr > 0) {
      paintPane(_frozenRowScrollRect, (true, false));
    }
    if (_fc > 0) {
      paintPane(_frozenColBand, (false, true));
    }
    if (_fr > 0 && _fc > 0) {
      paintPane(_frozenCornerRect, (true, true));
    }
  }

  int? _hitDrawingHandle(Offset local) {
    final int? index = selectedDrawingIndex;
    if (index == null || index < 0 || index >= sheet.drawings.length) {
      return null;
    }
    final int? handle = TransformHandles(
      _drawingRect(sheet.drawings[index]),
    ).hit(local, radius: 12);
    return handle == 8 ? null : handle;
  }

  void _resizeDrawing(Offset delta) {
    final int? index = selectedDrawingIndex;
    final int? handle = _drawingHandle;
    if (index == null || handle == null || index >= sheet.drawings.length) {
      return;
    }
    Rect r = _drawingRect(sheet.drawings[index]);
    switch (handle) {
      case 0:
        r = Rect.fromLTRB(
          r.left + delta.dx,
          r.top + delta.dy,
          r.right,
          r.bottom,
        );
      case 1:
        r = Rect.fromLTRB(r.left, r.top + delta.dy, r.right, r.bottom);
      case 2:
        r = Rect.fromLTRB(
          r.left,
          r.top + delta.dy,
          r.right + delta.dx,
          r.bottom,
        );
      case 3:
        r = Rect.fromLTRB(r.left, r.top, r.right + delta.dx, r.bottom);
      case 4:
        r = Rect.fromLTRB(
          r.left,
          r.top,
          r.right + delta.dx,
          r.bottom + delta.dy,
        );
      case 5:
        r = Rect.fromLTRB(r.left, r.top, r.right, r.bottom + delta.dy);
      case 6:
        r = Rect.fromLTRB(
          r.left + delta.dx,
          r.top,
          r.right,
          r.bottom + delta.dy,
        );
      case 7:
        r = Rect.fromLTRB(r.left + delta.dx, r.top, r.right, r.bottom);
    }
    if (r.width < 40 || r.height < 40) {
      return;
    }
    onResizeDrawing?.call(
      left: (_contentX(r.left)),
      top: (_contentY(r.top)),
      width: r.width / viewport.scale,
      height: r.height / viewport.scale,
    );
  }

  double _contentX(double screenX) {
    if (_rtl) {
      return (size.width - _headW - screenX + viewport.origin.dx) /
          viewport.scale;
    }
    return (screenX - _headW + viewport.origin.dx) / viewport.scale;
  }

  double _contentY(double screenY) {
    return (screenY - _barH - _headH + viewport.origin.dy) / viewport.scale;
  }

  Rect get _vTrack {
    return Rect.fromLTWH(
      size.width - _scrollBar,
      _barH + _headH,
      _scrollBar,
      size.height - _barH - _headH - _scrollBar,
    );
  }

  Rect get _hTrack {
    return Rect.fromLTWH(
      _rtl ? _scrollBar : 0,
      size.height - _scrollBar,
      size.width - _scrollBar,
      _scrollBar,
    );
  }

  String? _hitScrollBar(Offset local) {
    if (_vTrack.contains(local)) {
      return 'v';
    }
    if (_hTrack.contains(local)) {
      return 'h';
    }
    return null;
  }

  void _jumpScroll(Offset local) {
    final Size content = _sheetContentSize;
    if (_scrollV) {
      final double maxY = math.max(0, content.height - size.height);
      final double t = ((local.dy - _vTrack.top) / _vTrack.height).clamp(0, 1);
      viewport.origin = Offset(viewport.origin.dx, maxY * t);
    }
    if (_scrollH) {
      final double maxX = math.max(0, content.width - size.width);
      final double t = ((local.dx - _hTrack.left) / _hTrack.width).clamp(0, 1);
      viewport.origin = Offset(maxX * t, viewport.origin.dy);
    }
  }

  void _dragScroll(Offset delta) {
    final Size content = _sheetContentSize;
    if (_scrollV && _vTrack.height > 0) {
      final double maxY = math.max(0, content.height - size.height);
      viewport.origin = Offset(
        viewport.origin.dx,
        viewport.origin.dy + delta.dy * (maxY / _vTrack.height),
      );
    }
    if (_scrollH && _hTrack.width > 0) {
      final double maxX = math.max(0, content.width - size.width);
      viewport.origin = Offset(
        viewport.origin.dx + delta.dx * (maxX / _hTrack.width),
        viewport.origin.dy,
      );
    }
  }

  void _paintScrollBars(Canvas canvas) {
    final Size content = _sheetContentSize;
    final Paint track = Paint()..color = const Color(0xFFD8D8D8);
    final Paint thumb = Paint()..color = const Color(0xFF7A7A7A);
    canvas.drawRect(_vTrack, track);
    canvas.drawRect(_hTrack, track);
    final double maxY = math.max(0, content.height - size.height);
    final double maxX = math.max(0, content.width - size.width);
    final double vThumbH = (_vTrack.height * (size.height / content.height))
        .clamp(22.0, _vTrack.height);
    final double hThumbW = (_hTrack.width * (size.width / content.width)).clamp(
      22.0,
      _hTrack.width,
    );
    final double vY = maxY <= 0
        ? _vTrack.top
        : _vTrack.top +
              (_vTrack.height - vThumbH) * (viewport.origin.dy / maxY);
    final double hX = maxX <= 0
        ? _hTrack.left
        : _hTrack.left +
              (_hTrack.width - hThumbW) * (viewport.origin.dx / maxX);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(_vTrack.left + 2, vY, _vTrack.width - 4, vThumbH),
        const Radius.circular(4),
      ),
      thumb,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(hX, _hTrack.top + 2, hThumbW, _hTrack.height - 4),
        const Radius.circular(4),
      ),
      thumb,
    );
  }

  bool _drawingVisibleAt(SmlDrawing drawing, Offset local) {
    if (drawing.col >= _fc && drawing.row >= _fr) {
      return _unfrozenRect.contains(local);
    }
    if (drawing.row < _fr && drawing.col >= _fc) {
      return _frozenRowScrollRect.contains(local);
    }
    if (drawing.col < _fc && drawing.row >= _fr) {
      return _frozenColBand.contains(local);
    }
    return _frozenCornerRect.contains(local);
  }

  int? _hitDrawing(Offset local) {
    for (int i = sheet.drawings.length - 1; i >= 0; i--) {
      final SmlDrawing drawing = sheet.drawings[i];
      if (_drawingVisibleAt(drawing, local) &&
          _drawingRect(drawing).contains(local)) {
        return i;
      }
    }
    return null;
  }

  SmlCellRef? _hitCell(Offset local) {
    final bool inFrozenCol =
        _fc > 0 &&
        (_rtl
            ? local.dx >= size.width - _headW - _frozenW &&
                  local.dx < size.width - _headW
            : local.dx >= _headW && local.dx < _headW + _frozenW);
    final bool inFrozenRow =
        _fr > 0 &&
        local.dy >= _barH + _headH &&
        local.dy < _barH + _headH + _frozenH;
    final double x = _rtl
        ? (size.width - _headW) -
              local.dx +
              (inFrozenCol ? 0 : viewport.origin.dx)
        : local.dx - _headW + (inFrozenCol ? 0 : viewport.origin.dx);
    final double y =
        local.dy - _barH - _headH + (inFrozenRow ? 0 : viewport.origin.dy);
    if (x < 0 && y < 0) {
      return const SmlCellRef(0, 0);
    }
    final int col = _columnAt(x / viewport.scale);
    final int row = _rowAt(y / viewport.scale);
    final SmlCellRef hit = SmlCellRef(col, row);
    return sheet.mergeAtRef(hit)?.origin ?? hit;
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
      ..textDirection = sheet.rightToLeft
          ? TextDirection.rtl
          : this.config.textDirection;
  }

  @override
  /// paint API.
  void paint(PaintingContext context, Offset offset) {
    final conditionalFormats = _conditionalFormatsForPaint();
    final Canvas canvas = context.canvas;
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.drawRect(Offset.zero & size, Paint()..color = _theme.pageBackground);
    final List<(FormulaRefSpan, Color)> formulaRefs = editing
        ? FormulaRefStyle.colored(editText)
        : const <(FormulaRefSpan, Color)>[];
    if (config.showFormulaBar) {
      _paintFormulaBar(canvas, formulaRefs);
    }
    final int firstCol = _columnAt(viewport.origin.dx / viewport.scale);
    final int firstRow = _rowAt(viewport.origin.dy / viewport.scale);
    final int lastCol = _lastVisibleCol(firstCol);
    final int lastRow = _lastVisibleRow(firstRow);
    final int scrollCol0 = firstCol < _fc ? _fc : firstCol;
    final int scrollRow0 = firstRow < _fr ? _fr : firstRow;
    final (int selC0, int selC1, int selR0, int selR1) = _selectionBounds();
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, _barH, size.width, size.height - _barH));
    _paintPane(
      canvas,
      clip: _unfrozenRect,
      frozenRows: false,
      frozenCols: false,
      r0: scrollRow0,
      r1: lastRow,
      c0: scrollCol0,
      c1: lastCol,
      formulaRefs: formulaRefs,
      conditionalFormats: conditionalFormats,
    );
    if (_fr > 0) {
      _paintPane(
        canvas,
        clip: _frozenRowScrollRect,
        frozenRows: true,
        frozenCols: false,
        r0: 0,
        r1: _fr,
        c0: scrollCol0,
        c1: lastCol,
        formulaRefs: formulaRefs,
        conditionalFormats: conditionalFormats,
      );
    }
    if (_fc > 0) {
      _paintPane(
        canvas,
        clip: _frozenColBand,
        frozenRows: false,
        frozenCols: true,
        r0: scrollRow0,
        r1: lastRow,
        c0: 0,
        c1: _fc,
        formulaRefs: formulaRefs,
        conditionalFormats: conditionalFormats,
      );
    }
    if (_fr > 0 && _fc > 0) {
      _paintPane(
        canvas,
        clip: _frozenCornerRect,
        frozenRows: true,
        frozenCols: true,
        r0: 0,
        r1: _fr,
        c0: 0,
        c1: _fc,
        formulaRefs: formulaRefs,
        conditionalFormats: conditionalFormats,
      );
    }
    _paintSheetDrawings(canvas);
    if (config.showGridHeaders) {
      void paintColHeader(int c) {
        _paintGridHeader(
          canvas,
          Rect.fromLTWH(_colLeft(c), _barH, _colWAt(c), _headH),
          c,
          column: true,
          selected: config.allowsSelection && c >= selC0 && c <= selC1,
        );
      }

      void paintRowHeader(int r) {
        if (_rowHAt(r) <= 0) {
          return;
        }
        _paintGridHeader(
          canvas,
          Rect.fromLTWH(_rowHeadLeft, _rowTopY(r), _headW, _rowHAt(r)),
          r,
          column: false,
          selected: config.allowsSelection && r >= selR0 && r <= selR1,
        );
      }

      canvas.save();
      canvas.clipRect(_scrollColHeaderRect);
      for (int c = scrollCol0; c < lastCol; c++) {
        paintColHeader(c);
      }
      canvas.restore();
      canvas.save();
      canvas.clipRect(_frozenColHeaderRect);
      for (int c = 0; c < _fc; c++) {
        paintColHeader(c);
      }
      canvas.restore();
      canvas.save();
      canvas.clipRect(_scrollRowHeaderRect);
      for (int r = scrollRow0; r < lastRow; r++) {
        paintRowHeader(r);
      }
      canvas.restore();
      for (int r = 0; r < _fr; r++) {
        paintRowHeader(r);
      }
      canvas.drawRect(
        Rect.fromLTWH(_rowHeadLeft, _barH, _headW, _headH),
        Paint()..color = _theme.headerFill,
      );
    }
    if (_fr > 0 || _fc > 0) {
      final Paint freezeLine = Paint()
        ..color = _theme.chromeText.withValues(alpha: 0.55)
        ..strokeWidth = 2.5;
      if (_fr > 0) {
        final double y = _barH + _headH + _frozenH;
        canvas.drawLine(Offset(0, y), Offset(size.width, y), freezeLine);
      }
      if (_fc > 0) {
        final double x = _rtl
            ? size.width - _headW - _frozenW
            : _headW + _frozenW;
        canvas.drawLine(Offset(x, _barH), Offset(x, size.height), freezeLine);
      }
    }
    canvas.restore();
    _paintSheetInsertHandles(canvas);
    _paintFunctionAssist(canvas);
    _paintScrollBars(canvas);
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
}

class _SheetInsertHit {
  const _SheetInsertHit({
    required this.column,
    required this.index,
    required this.button,
  });

  /// column API.
  final bool column;

  /// index API.
  final int index;

  /// button API.
  final Rect button;
}

typedef _CellTextLayout = ({
  String label,
  SmlHAlign align,
  Color ink,
  bool bold,
  double fontSize,
  String? fontFamily,
  bool rtl,
  bool wrap,
  double maxWidth,
});

/// Vertical picture bounds in worksheet coordinates, grouped by frozen pane.
final class _SheetDrawingIndex {
  final pictures = <_DrawingSpan>[];
  final otherDrawings = <int>[];
  final _prefixBottoms = <double>[];

  void prepare() {
    pictures.sort((a, b) => a.top.compareTo(b.top));
    var bottom = double.negativeInfinity;
    for (final picture in pictures) {
      bottom = math.max(bottom, picture.bottom);
      _prefixBottoms.add(bottom);
    }
  }

  List<int> visible(double top, double bottom) {
    // Find the first picture that could reach the viewport, even if its
    // anchor is several rows above it.
    var low = 0;
    var high = pictures.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_prefixBottoms[middle] < top) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return [
      ...otherDrawings,
      for (var i = low; i < pictures.length && pictures[i].top <= bottom; i++)
        if (pictures[i].bottom >= top) pictures[i].index,
    ];
  }
}

final class _SheetPanePictures {
  _SheetPanePictures({
    required this.firstColumn,
    required this.endColumn,
    required this.scale,
    required this.size,
  });

  final int firstColumn;
  final int endColumn;
  final double scale;
  final Size size;
  final bands = <int, _SheetBandPictures>{};

  void dispose() {
    for (final band in bands.values) {
      band.dispose();
    }
    bands.clear();
  }
}

final class _SheetBandPictures {
  _SheetBandPictures(this.pan, this.layers);

  final Offset pan;
  final List<ui.Picture> layers;

  void dispose() {
    for (final picture in layers) {
      picture.dispose();
    }
  }
}

/// Prefix sums for the sparse authored size overrides used by the grid.
final class _SheetAxisOffsets {
  _SheetAxisOffsets(Map<int, double> sizes, this.defaultSize, int limit)
    : _indices =
          sizes.keys.where((index) => index >= 0 && index < limit).toList()
            ..sort() {
    for (final index in _indices) {
      _adjustments.add(_adjustments.last + sizes[index]! - defaultSize);
    }
  }

  final double defaultSize;
  final List<int> _indices;
  final List<double> _adjustments = [0];

  double offset(int index) {
    var first = 0;
    var end = _indices.length;
    while (first < end) {
      final middle = (first + end) >> 1;
      if (_indices[middle] < index) {
        first = middle + 1;
      } else {
        end = middle;
      }
    }
    return index * defaultSize + _adjustments[first];
  }

  int indexAt(double target, int limit) {
    if (target <= 0) return 0;
    var start = 0;
    var end = limit;
    while (start + 1 < end) {
      final middle = (start + end) >> 1;
      if (offset(middle) <= target) {
        start = middle;
      } else {
        end = middle;
      }
    }
    return start;
  }
}
