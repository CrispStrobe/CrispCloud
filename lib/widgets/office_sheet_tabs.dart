part of 'office_editor_ribbon.dart';

extension _SheetTabs on OfficeEditorRibbonState {
  // ---------------------------------------------------------------------------
  // Sheet tabs
  // ---------------------------------------------------------------------------

  SmlCell get _cell => _sheet.sheet.cell(_sheet.activeCell);

  List<Widget> _sheetTab(int tab, ThemeData theme) {
    switch (tab) {
      case 0:
        return _withDividers(<Widget>[
          _group('Clipboard', <Widget>[
            _bigButton(Icons.content_paste, 'Paste', _paste),
            _bigButton(Icons.cut, 'Cut', _cut),
            _bigButton(Icons.copy, 'Copy', _copy),
            _bigButton(Icons.select_all, 'Select all', _selectAll),
          ]),
          _group('Font', <Widget>[
            _sheetFontFamilyDropdown(),
            _sheetFontSizeDropdown(),
            _iconButton(
              Icons.format_bold,
              'Bold',
              _sheetBold,
              active: _cell.fontBold,
            ),
            _colorButton(
              Icons.format_color_text,
              'Font color',
              _cell.fontRgb,
              _sheetFontColorValue,
            ),
            _colorButton(
              Icons.format_color_fill,
              'Fill color',
              _cell.fillRgb,
              _sheetFillValue,
              allowNone: true,
            ),
            _iconButton(
              Icons.format_clear,
              'Clear formatting',
              _sheetClearFormat,
            ),
          ]),
          _group('Alignment', <Widget>[
            _iconButton(
              Icons.format_align_left,
              'Align left',
              () => _sheetAlign(SmlHAlign.left),
              active: _cell.horizontalAlign == SmlHAlign.left,
            ),
            _iconButton(
              Icons.format_align_center,
              'Align center',
              () => _sheetAlign(SmlHAlign.center),
              active: _cell.horizontalAlign == SmlHAlign.center,
            ),
            _iconButton(
              Icons.format_align_right,
              'Align right',
              () => _sheetAlign(SmlHAlign.right),
              active: _cell.horizontalAlign == SmlHAlign.right,
            ),
            _iconButton(
              Icons.clear_all,
              'General alignment',
              () => _sheetAlign(SmlHAlign.general),
              active: _cell.horizontalAlign == SmlHAlign.general,
            ),
            _iconButton(
              Icons.merge_type,
              'Merge & center',
              _sheet.toggleMergeAndCenter,
            ),
            _iconButton(Icons.call_split, 'Unmerge', _sheet.unmergeCells),
          ]),
          _group('Cells', <Widget>[
            _iconButton(
              Icons.add,
              'Insert row above',
              () => _sheet.insertSheetRows(after: false),
            ),
            _iconButton(
              Icons.add,
              'Insert row below',
              () => _sheet.insertSheetRows(after: true),
            ),
            _iconButton(
              Icons.add,
              'Insert column left',
              () => _sheet.insertSheetCols(after: false),
            ),
            _iconButton(
              Icons.add,
              'Insert column right',
              () => _sheet.insertSheetCols(after: true),
            ),
            _iconButton(Icons.delete_outline, 'Delete rows', _sheetDeleteRows),
            _iconButton(
              Icons.delete_outline,
              'Delete columns',
              _sheetDeleteCols,
            ),
            _iconButton(
              Icons.backspace_outlined,
              'Clear contents',
              _sheet.clearSelectedCells,
            ),
          ]),
          _group('Editing', <Widget>[
            _iconButton(Icons.search, 'Find (Ctrl+F)', widget.onFind),
            _bigMenuButton(Icons.sort, 'Sort', <PopupMenuEntry<VoidCallback>>[
              _actionItem(
                'Sort A → Z',
                () => _sheet.sortSelection(ascending: true),
              ),
              _actionItem(
                'Sort Z → A',
                () => _sheet.sortSelection(ascending: false),
              ),
            ]),
            _iconButton(
              Icons.filter_alt_outlined,
              'Filter',
              () => _sheet.filterSelection(),
            ),
            _iconButton(
              Icons.filter_alt_off_outlined,
              'Clear filter',
              _sheet.clearFilter,
            ),
          ]),
        ]);
      case 1:
        return _withDividers(<Widget>[
          _group('Rows & Columns', <Widget>[
            _bigMenuButton(Icons.add, 'Insert', <PopupMenuEntry<VoidCallback>>[
              _actionItem(
                'Rows above',
                () => _sheet.insertSheetRows(after: false),
              ),
              _actionItem(
                'Rows below',
                () => _sheet.insertSheetRows(after: true),
              ),
              _actionItem(
                'Columns left',
                () => _sheet.insertSheetCols(after: false),
              ),
              _actionItem(
                'Columns right',
                () => _sheet.insertSheetCols(after: true),
              ),
            ]),
            _bigMenuButton(
              Icons.delete_outline,
              'Delete',
              <PopupMenuEntry<VoidCallback>>[
                _actionItem('Rows', _sheetDeleteRows),
                _actionItem('Columns', _sheetDeleteCols),
              ],
            ),
            _bigButton(
              Icons.straighten,
              'Row height…',
              () => _sheetDimension(row: true),
            ),
            _bigButton(
              Icons.straighten,
              'Column width…',
              () => _sheetDimension(row: false),
            ),
            _iconButton(
              Icons.height,
              'Row height +',
              () => _sheet.nudgeRowHeight(6),
            ),
            _iconButton(
              Icons.height,
              'Row height −',
              () => _sheet.nudgeRowHeight(-6),
            ),
            _iconButton(
              Icons.swap_horiz,
              'Column width +',
              () => _sheet.nudgeColumnWidth(8),
            ),
            _iconButton(
              Icons.swap_horiz,
              'Column width −',
              () => _sheet.nudgeColumnWidth(-8),
            ),
          ]),
          _group('Tables', <Widget>[
            _bigButton(Icons.table_chart, 'Table', _sheetAddTable),
            _bigButton(Icons.comment_outlined, 'Comment', _sheetComment),
          ]),
          _group('Freeze', <Widget>[
            _bigButton(
              Icons.ac_unit,
              'Freeze panes',
              _sheet.toggleFreezePanes,
              active: _sheet.hasFrozenPanes,
            ),
            _iconButton(
              Icons.vertical_align_top,
              'Top row',
              _sheet.freezeTopRow,
            ),
            _iconButton(
              Icons.align_horizontal_left,
              'First column',
              _sheet.freezeFirstColumn,
            ),
          ]),
          _group('Data', <Widget>[
            _bigButton(
              Icons.filter_alt_outlined,
              'Filter',
              () => _sheet.filterSelection(),
            ),
            _iconButton(
              Icons.filter_alt_off_outlined,
              'Clear filter',
              _sheet.clearFilter,
            ),
            _iconButton(
              Icons.sort,
              'Sort ascending',
              () => _sheet.sortSelection(ascending: true),
            ),
            _iconButton(
              Icons.sort,
              'Sort descending',
              () => _sheet.sortSelection(ascending: false),
            ),
          ]),
        ]);
      case 2:
        return _withDividers(<Widget>[
          _group('Sort & Filter', <Widget>[
            _bigButton(
              Icons.sort,
              'Sort A → Z',
              () => _sheet.sortSelection(ascending: true),
            ),
            _bigButton(
              Icons.sort,
              'Sort Z → A',
              () => _sheet.sortSelection(ascending: false),
            ),
            _bigButton(
              Icons.filter_alt_outlined,
              'Filter',
              () => _sheet.filterSelection(),
            ),
            _bigButton(
              Icons.filter_alt_off_outlined,
              'Clear',
              _sheet.clearFilter,
            ),
          ]),
          _group('Sheet', <Widget>[
            _bigButton(
              Icons.ac_unit,
              'Freeze panes',
              _sheet.toggleFreezePanes,
              active: _sheet.hasFrozenPanes,
            ),
            _iconButton(
              Icons.vertical_align_top,
              'Freeze top row',
              _sheet.freezeTopRow,
            ),
            _iconButton(
              Icons.align_horizontal_left,
              'Freeze first column',
              _sheet.freezeFirstColumn,
            ),
            _iconButton(
              Icons.format_textdirection_r_to_l,
              'Right-to-left',
              _sheet.toggleSheetRightToLeft,
              active: _sheet.sheet.rightToLeft,
            ),
          ]),
          _group('Protect', <Widget>[
            _bigButton(
              Icons.lock_outline,
              'Protect',
              _sheetProtect,
              active: _sheet.sheet.protection != null,
            ),
            _bigButton(Icons.lock_open, 'Unprotect', _sheetUnprotect),
          ]),
          _group('Comments', <Widget>[
            _bigButton(Icons.comment_outlined, 'New comment', _sheetComment),
          ]),
        ]);
      case 3:
        return _withDividers(<Widget>[
          _group('Show', <Widget>[
            _bigButton(
              Icons.functions,
              widget.config.showFormulaBar
                  ? 'Hide formula bar'
                  : 'Show formula bar',
              () => _setConfig(showFormulaBar: !widget.config.showFormulaBar),
              active: widget.config.showFormulaBar,
            ),
            _bigButton(
              Icons.grid_on,
              widget.config.showGridlines ? 'Hide gridlines' : 'Show gridlines',
              () => _setConfig(showGridlines: !widget.config.showGridlines),
              active: widget.config.showGridlines,
            ),
            _bigButton(
              Icons.view_column_outlined,
              widget.config.showGridHeaders ? 'Hide headers' : 'Show headers',
              () => _setConfig(showGridHeaders: !widget.config.showGridHeaders),
              active: widget.config.showGridHeaders,
            ),
          ]),
          _group('Measurements', <Widget>[_unitControl()]),
          _zoomGroup(),
          _documentModeGroup(),
          _group('Workspace', <Widget>[
            _bigButton(
              Icons.keyboard_arrow_up,
              _collapsed ? 'Expand' : 'Collapse',
              () => _updateView(() => _collapsed = !_collapsed),
              active: _collapsed,
            ),
          ]),
          _group('Help', <Widget>[
            _bigButton(
              Icons.keyboard_outlined,
              'Shortcuts',
              () => showOfficeShortcuts(context, 'sheet'),
            ),
            _bigButton(Icons.info_outline, 'About', _aboutEditor),
          ]),
        ]);
      default:
        return const <Widget>[];
    }
  }
}
