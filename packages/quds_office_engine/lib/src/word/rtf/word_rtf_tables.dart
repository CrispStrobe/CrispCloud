part of 'word_rtf.dart';

final class _UnsupportedRtfTable implements Exception {
  const _UnsupportedRtfTable();
}

final class _RtfTableRow {
  _RtfTableDefinition? definition;
  final cells = <List<WmlBlock>>[];
  List<WmlBlock> paragraphs = [];
  bool lastRow = false;
}

final class _RtfTableDefinition {
  static const maxColumns = 64;
  int leftTwips = 0;
  bool header = false;
  final cells = <_RtfCellDefinition>[];
  _RtfCellDefinition nextCell = _RtfCellDefinition();
}

enum _RtfHorizontalMerge { none, restart, continuation }

final class _RtfCellDefinition {
  int rightTwips = 0;
  String? fill;
  _RtfHorizontalMerge horizontal = _RtfHorizontalMerge.none;
  WmlVMerge vertical = WmlVMerge.none;
  WmlCellVerticalAlignment? verticalAlignment;
  final borders = <WmlCellEdge, _RtfCellBorder>{};
  _RtfCellBorder? activeBorder;
}

final class _RtfCellBorder {
  String style = 'none';
  String? color;
  double? width;
}

extension _RtfTableImport on _WordRtf {
  bool _readTableControl(String word, int? value) {
    switch (word) {
      case 'intbl':
        _state.inTable = value != 0;
      case 'trowd':
        _startTableRow().definition = _RtfTableDefinition();
      case 'cell':
        _openInheritedTableRow();
        final row = _tableRow;
        if (row == null || row.cells.length >= _RtfTableDefinition.maxColumns) {
          throw const _UnsupportedRtfTable();
        }
        if (_text.isNotEmpty || _paragraph.inlines.isNotEmpty) {
          _finishParagraph();
        }
        _reserveNode();
        row.cells.add(row.paragraphs);
        row.paragraphs = [];
      case 'row':
        _finishTableRow();
      case 'lastrow':
        _startTableRow().lastRow = true;
      case 'nestcell' || 'nestrow':
        throw const _UnsupportedRtfTable();
      case 'itap' when value != null && value > 1:
        throw const _UnsupportedRtfTable();
      default:
        final definition = _tableRow?.definition;
        if (definition == null) return false;
        return _readTableDefinition(definition, word, value);
    }
    return true;
  }

  bool _readTableDefinition(
    _RtfTableDefinition definition,
    String word,
    int? value,
  ) {
    switch (word) {
      case 'trleft' when value != null:
        definition.leftTwips = value;
      case 'trhdr':
        definition.header = value != 0;
      case 'clmgf':
        definition.nextCell.horizontal = _RtfHorizontalMerge.restart;
      case 'clmrg':
        definition.nextCell.horizontal = _RtfHorizontalMerge.continuation;
      case 'clvmgf':
        definition.nextCell.vertical = WmlVMerge.restart;
      case 'clvmrg':
        definition.nextCell.vertical = WmlVMerge.cont;
      case 'clcbpat':
        definition.nextCell.fill = _color(value);
      case 'clvertalt' || 'clvertalc' || 'clvertalb':
        definition.nextCell.verticalAlignment = switch (word) {
          'clvertalc' => WmlCellVerticalAlignment.center,
          'clvertalb' => WmlCellVerticalAlignment.bottom,
          _ => WmlCellVerticalAlignment.top,
        };
      case 'clbrdrt' || 'clbrdrl' || 'clbrdrb' || 'clbrdrr':
        final edge = switch (word) {
          'clbrdrt' => WmlCellEdge.top,
          'clbrdrl' => WmlCellEdge.left,
          'clbrdrb' => WmlCellEdge.bottom,
          _ => WmlCellEdge.right,
        };
        final cell = definition.nextCell;
        cell.activeBorder = cell.borders[edge] = _RtfCellBorder();
      case 'brdrnil' ||
          'brdrnone' ||
          'brdrs' ||
          'brdrdb' ||
          'brdrdot' ||
          'brdrdash':
        definition.nextCell.activeBorder?.style = switch (word) {
          'brdrs' => 'solid',
          'brdrdb' => 'double',
          'brdrdot' => 'dotted',
          'brdrdash' => 'dashed',
          _ => 'none',
        };
      case 'brdrw' when value != null:
        definition.nextCell.activeBorder?.width = value.clamp(1, 120) / 20;
      case 'brdrcf':
        definition.nextCell.activeBorder?.color = _color(value);
      case 'tcelld':
        definition.nextCell = _RtfCellDefinition();
      case 'cellx' when value != null:
        if (definition.cells.length >= _RtfTableDefinition.maxColumns) {
          throw const _UnsupportedRtfTable();
        }
        definition.cells.add(definition.nextCell..rightTwips = value);
        definition.nextCell = _RtfCellDefinition();
      default:
        return false;
    }
    return true;
  }

  void _openInheritedTableRow() {
    if (preserveTables && _state.inTable && _tableRow == null) {
      _startTableRow();
    }
  }

  _RtfTableRow _startTableRow() {
    final active = _tableRow;
    if (active != null) return active;
    if (_text.isNotEmpty || _paragraph.inlines.isNotEmpty) {
      _finishParagraph();
    }
    return _tableRow = _RtfTableRow();
  }

  void _detachTable() {
    final table = _table;
    if (table != null) {
      _finalizeTableGrid(table);
      _tableEdges
        ..clear()
        ..add(0);
    }
    _table = null;
    _previousRowDefinition = null;
  }

  void _finishTableRow() {
    final row = _tableRow;
    final definition = row?.definition ?? _previousRowDefinition;
    if (row == null ||
        definition == null ||
        row.cells.isEmpty ||
        definition.cells.length != row.cells.length ||
        row.paragraphs.isNotEmpty ||
        _paragraph.inlines.isNotEmpty ||
        _text.isNotEmpty) {
      throw const _UnsupportedRtfTable();
    }

    final cells = _buildRowCells(row, definition);
    _reserveNode();
    final table = _table ??= WmlTable();
    if (table.rows.isEmpty) {
      _reserveNode();
      _blocks.add(table);
    }
    table.rows.add(WmlTableRow(cells: cells, repeatHeader: definition.header));
    _tableRow = null;
    if (row.lastRow) {
      _state.inTable = false;
      _detachTable();
    } else {
      _previousRowDefinition = definition;
    }
  }

  List<WmlTableCell> _buildRowCells(
    _RtfTableRow row,
    _RtfTableDefinition definition,
  ) {
    var left = definition.leftTwips;
    final cells = <WmlTableCell>[];
    WmlTableCell? horizontalOrigin;
    for (final (index, column) in definition.cells.indexed) {
      // Check coordinates before subtracting them to avoid integer overflow.
      const maxCoordinate = 100000;
      final right = column.rightTwips;
      if (left < -maxCoordinate ||
          left > maxCoordinate ||
          right < -maxCoordinate ||
          right > maxCoordinate ||
          right <= left) {
        throw const _UnsupportedRtfTable();
      }

      _tableEdges.add(right - definition.leftTwips);
      if (_tableEdges.length > _RtfTableDefinition.maxColumns + 1) {
        throw const _UnsupportedRtfTable();
      }
      final width = (right - left) / 20;
      final borders = {
        for (final entry in column.borders.entries)
          entry.key: WmlCellBorder(
            style: entry.value.style,
            color: entry.value.color,
            width: entry.value.width,
          ),
      };
      final content = row.cells[index];
      if (column.horizontal == _RtfHorizontalMerge.continuation) {
        final origin = horizontalOrigin;
        if (origin == null ||
            (column.vertical != WmlVMerge.none &&
                column.vertical != origin.vMerge)) {
          throw const _UnsupportedRtfTable();
        }
        origin.width = origin.width! + width;
        origin.blocks.addAll(content);
        origin.borders.remove(WmlCellEdge.right);
        final rightEdge = borders[WmlCellEdge.right];
        if (rightEdge != null) origin.borders[WmlCellEdge.right] = rightEdge;
      } else {
        final cell = WmlTableCell(
          blocks: List.of(content),
          vMerge: column.vertical,
          width: width,
          fillColor: column.fill,
          verticalAlignment: column.verticalAlignment,
          borders: borders,
        );
        cells.add(cell);
        horizontalOrigin = column.horizontal == _RtfHorizontalMerge.restart
            ? cell
            : null;
      }
      left = right;
    }
    return cells;
  }

  void _finalizeTableGrid(WmlTable table) {
    final edges = _tableEdges.toList()..sort();
    final columns = {for (final (index, edge) in edges.indexed) edge: index};
    table.grid = [
      for (var index = 1; index < edges.length; index++)
        (edges[index] - edges[index - 1]) / 20,
    ];
    var above = <(int, int), ({WmlTableCell cell, int row})>{};
    var current = <(int, int), ({WmlTableCell cell, int row})>{};
    for (final (rowIndex, row) in table.rows.indexed) {
      var right = 0;
      var start = 0;
      for (final cell in row.cells) {
        right += (cell.width! * 20).round();
        final end = columns[right]!;
        cell.gridSpan = end - start;
        final extent = (start, end);
        switch (cell.vMerge) {
          case WmlVMerge.restart:
            current[extent] = (cell: cell, row: rowIndex);
          case WmlVMerge.cont:
            final origin = above[extent];
            if (origin == null ||
                rowIndex - origin.row >= 1000 ||
                cell.blocks.whereType<WmlParagraph>().any(
                  (paragraph) => paragraph.inlines.isNotEmpty,
                )) {
              throw const _UnsupportedRtfTable();
            }
            final bottomEdge = cell.borders[WmlCellEdge.bottom];
            if (bottomEdge != null) {
              origin.cell.borders[WmlCellEdge.bottom] = bottomEdge;
            }
            current[extent] = origin;
          case WmlVMerge.none:
            break;
        }
        start = end;
      }
      row.gridAfter = table.grid.length - start;
      (above, current) = (current, above);
      current.clear();
    }
  }
}
