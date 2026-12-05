import 'package:quds_office_engine/quds_office_engine.dart';

/// A table's structure and geometry, retaining the objects edited by commands.
///
/// Deep clones are appropriate for independent documents. History must restore
/// the original rows, cells and child blocks: later text, frame and drawing
/// commands keep references to those objects. Each state copies scalar values
/// and list membership while leaving child content to its own history commands.
class WordTableHistoryState {
  WordTableHistoryState.capture(this.table)
    : _grid = List<double>.of(table.grid),
      _properties = table.properties.copy(),
      _rows = [for (final row in table.rows) _RowState(row)];

  final WmlTable table;
  final List<double> _grid;
  final WmlTableProps _properties;
  final List<_RowState> _rows;

  void restore() {
    table.grid
      ..clear()
      ..addAll(_grid);
    table.properties = _properties.copy();
    table.rows
      ..clear()
      ..addAll(_rows.map((state) => state.row));
    for (final state in _rows) {
      state.restore();
    }
  }
}

class _RowState {
  _RowState(this.row)
    : _height = row.height,
      _heightIsExact = row.heightIsExact,
      _cellSpacingTwips = row.cellSpacingTwips,
      _tableSpacingExceptionTwips = row.tableSpacingExceptionTwips,
      _tableMarginException = row.tableMarginException,
      _cantSplit = row.cantSplit,
      _repeatHeader = row.repeatHeader,
      _gridBefore = row.gridBefore,
      _gridAfter = row.gridAfter,
      _cells = [for (final cell in row.cells) _CellState(cell)];

  final WmlTableRow row;
  final double? _height;
  final bool _heightIsExact;
  final int? _cellSpacingTwips;
  final int? _tableSpacingExceptionTwips;
  final WmlRowCellMargins? _tableMarginException;
  final bool _cantSplit;
  final bool _repeatHeader;
  final int _gridBefore;
  final int _gridAfter;
  final List<_CellState> _cells;

  void restore() {
    row
      ..height = _height
      ..heightIsExact = _heightIsExact
      ..cellSpacingTwips = _cellSpacingTwips
      ..tableSpacingExceptionTwips = _tableSpacingExceptionTwips
      ..tableMarginException = _tableMarginException
      ..cantSplit = _cantSplit
      ..repeatHeader = _repeatHeader
      ..gridBefore = _gridBefore
      ..gridAfter = _gridAfter;
    row.cells
      ..clear()
      ..addAll(_cells.map((state) => state.cell));
    for (final state in _cells) {
      state.restore();
    }
  }
}

class _CellState {
  _CellState(this.cell)
    : _blocks = List<WmlBlock>.of(cell.blocks),
      _span = cell.gridSpan,
      _merge = cell.vMerge,
      _width = cell.width,
      _sourceWidthXml = cell.sourceWidthXml,
      _sourceWidthPoints = cell.sourceWidthPoints,
      _fill = cell.directFillColor,
      _styleFill = cell.importedStyleFill,
      _padding = cell.padding,
      _sourceCellMargins = cell.sourceCellMargins,
      _vertical = cell.verticalAlignment,
      _noWrap = cell.noWrap,
      _fitText = cell.nativeFitText,
      _borders = Map.of(cell.borders),
      _topBorderSections = List.unmodifiable(cell.topBorderSections),
      _bottomBorderSections = List.unmodifiable(cell.bottomBorderSections),
      _top = cell.borderTop,
      _bottom = cell.borderBottom,
      _left = cell.borderLeft,
      _right = cell.borderRight;

  final WmlTableCell cell;
  final List<WmlBlock> _blocks;
  final int _span;
  final WmlVMerge _merge;
  final double? _width;
  final String? _sourceWidthXml;
  final double? _sourceWidthPoints;
  final String? _fill;
  final String? _styleFill;
  final WmlCellPadding? _padding;
  final WmlSourceCellMargins? _sourceCellMargins;
  final WmlCellVerticalAlignment? _vertical;
  final bool? _noWrap;
  final String? _fitText;
  final Map<WmlCellEdge, WmlCellBorder> _borders;
  final List<WordTableBorderSection> _topBorderSections;
  final List<WordTableBorderSection> _bottomBorderSections;
  final bool? _top;
  final bool? _bottom;
  final bool? _left;
  final bool? _right;

  void restore() {
    cell
      ..gridSpan = _span
      ..vMerge = _merge
      ..width = _width
      ..sourceWidthXml = _sourceWidthXml
      ..sourceWidthPoints = _sourceWidthPoints
      ..directFillColor = _fill
      ..importedStyleFill = _styleFill
      ..padding = _padding
      ..sourceCellMargins = _sourceCellMargins
      ..verticalAlignment = _vertical
      ..noWrap = _noWrap
      ..nativeFitText = _fitText
      ..borders = Map.of(_borders)
      ..borderTop = _top
      ..topBorderSections = _topBorderSections
      ..borderBottom = _bottom
      ..bottomBorderSections = _bottomBorderSections
      ..borderLeft = _left
      ..borderRight = _right;
    cell.blocks
      ..clear()
      ..addAll(_blocks);
  }
}
