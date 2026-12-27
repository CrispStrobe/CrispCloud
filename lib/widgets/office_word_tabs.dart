part of 'office_editor_ribbon.dart';

extension _WordTabs on OfficeEditorRibbonState {
  // ---------------------------------------------------------------------------
  // Word tabs
  // ---------------------------------------------------------------------------

  WmlRunProps get _runProps => _word.activeRunProps;

  WmlParagraphProps? get _paraProps {
    final List<WmlParagraph> paras = _word.isEditingComment
        ? _word.selectedComment!.paragraphs
        : _word.isEditingHeaderFooter
        ? _word.headerFooterParagraphs
        : _word.document.paragraphs.toList();
    if (paras.isEmpty) return null;
    final int index = _word.caret.paragraphIndex.clamp(0, paras.length - 1);
    return paras[index].properties;
  }

  List<Widget> _wordTab(int tab, ThemeData theme) {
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
            _fontFamilyDropdown(),
            _fontSizeDropdown(),
            _iconButton(
              Icons.format_bold,
              'Bold (Ctrl+B)',
              _toggleBold,
              active: _runProps.bold,
            ),
            _iconButton(
              Icons.format_italic,
              'Italic (Ctrl+I)',
              _toggleItalic,
              active: _runProps.italic,
            ),
            _underlineControl(),
            _iconButton(
              Icons.format_strikethrough,
              'Strikethrough',
              _toggleStrike,
              active: _runProps.strike,
            ),
            _vertAlignControl(),
            _colorButton(
              Icons.format_color_text,
              'Font color',
              _runProps.color,
              _setTextColor,
            ),
            _colorButton(
              Icons.highlight,
              'Highlight',
              _runProps.highlight ?? '',
              _setHighlight,
              allowNone: true,
            ),
            _iconButton(Icons.more_horiz, 'Font settings…', _wordFontDialog),
          ]),
          _group('Paragraph', <Widget>[
            _iconButton(
              Icons.format_list_bulleted,
              'Bullets',
              () => _toggleList(false),
            ),
            _iconButton(
              Icons.format_list_numbered,
              'Numbering',
              () => _toggleList(true),
            ),
            _iconButton(
              Icons.format_indent_decrease,
              'Decrease indent',
              () => _nudgeIndent(-18),
            ),
            _iconButton(
              Icons.format_indent_increase,
              'Increase indent',
              () => _nudgeIndent(18),
            ),
            _alignControl(),
            _lineSpacingControl(),
            _wordDirectionControl(),
            _iconButton(
              Icons.more_horiz,
              'Paragraph settings…',
              _wordParagraphDialog,
            ),
            _iconButton(
              Icons.straighten,
              'Tabs and indents…',
              () => showWordTabIndentDialog(
                context,
                controller: _word,
                unit: widget.config.lengthUnit,
                translate: context.tr,
              ),
            ),
          ]),
          _group('Styles', <Widget>[
            _wordStyleDropdown(),
            _iconButton(
              Icons.tune,
              'Style tabs and indents…',
              _wordStyleGeometry,
            ),

            _iconButton(
              Icons.format_clear,
              'Clear formatting',
              _clearWordFormat,
            ),
          ]),
          _group('Editing', <Widget>[
            _iconButton(Icons.search, 'Find (Ctrl+F)', widget.onFind),
            _iconButton(Icons.find_replace, 'Replace', _c.requestReplace),
            _iconButton(Icons.comment_outlined, 'New comment', _insertComment),
          ]),
        ]);
      case 1:
        final bool inTable = _word.isInTable;
        return _withDividers(<Widget>[
          _group('Pages', <Widget>[
            _bigButton(Icons.insert_page_break, 'Page break', _pageBreak),
            _bigButton(Icons.horizontal_split, 'Section break', _sectionBreak),
            _bigButton(Icons.vertical_split, 'Column break', _columnBreak),
          ]),
          _group('Tables', <Widget>[
            _bigButton(Icons.table_chart, 'Table', _insertTable),
            _iconButton(
              Icons.playlist_add,
              'Insert row above',
              () => _word.insertTableRow(after: false),
              enabled: inTable,
            ),
            _iconButton(
              Icons.playlist_add,
              'Insert row below',
              () => _word.insertTableRow(after: true),
              enabled: inTable,
            ),
            _iconButton(
              Icons.view_week_outlined,
              'Insert column left',
              () => _word.insertTableColumn(after: false),
              enabled: inTable,
            ),
            _iconButton(
              Icons.view_week_outlined,
              'Insert column right',
              () => _word.insertTableColumn(after: true),
              enabled: inTable,
            ),
            _iconButton(
              Icons.delete_outline,
              'Delete row',
              () => _word.deleteTableRow(),
              enabled: inTable,
            ),
            _iconButton(
              Icons.delete_outline,
              'Delete column',
              () => _word.deleteTableColumn(),
              enabled: inTable,
            ),
            _iconButton(
              Icons.delete_forever_outlined,
              'Delete table',
              () => _word.deleteTable(),
              enabled: inTable,
            ),
            _iconButton(
              Icons.merge_type,
              'Merge cells',
              _word.mergeTableCells,
              enabled: inTable,
            ),
            _iconButton(
              Icons.call_split,
              'Unmerge cells',
              _word.unmergeTableCells,
              enabled: inTable,
            ),
          ]),
          _group('Illustrations', <Widget>[
            _bigButton(Icons.image_outlined, 'Picture', _wordInsertPicture),
          ]),
          _group('Notes', <Widget>[
            _bigButton(
              Icons.format_list_numbered,
              'Footnote',
              () => _insertNote(endnote: false),
              enabled: _canMutate,
            ),
            _bigButton(
              Icons.notes,
              'Endnote',
              () => _insertNote(endnote: true),
              enabled: _canMutate,
            ),
          ]),
          _group('Links', <Widget>[
            _bigButton(Icons.link, 'Hyperlink', _insertHyperlink),
            _bigButton(Icons.comment_outlined, 'Comment', _insertComment),
          ]),
          if (widget.onZotero != null)
            _group('References', <Widget>[
              _bigButton(
                Icons.format_quote,
                'Zotero',
                widget.onZotero!,
                enabled: _canMutate,
              ),
            ]),
          _group('Header & Footer', <Widget>[
            _bigButton(Icons.web_asset, 'Header', _beginHeader),
            _bigButton(Icons.web_asset_off, 'Footer', _beginFooter),
            _iconButton(Icons.pin, 'Page number', _insertPageNumber),
            _iconButton(
              Icons.pin_end,
              'Total pages',
              () => _word.insertField(WmlFieldKind.numPages),
            ),
            if (_word.isEditingHeaderFooter)
              _iconButton(
                Icons.check,
                'Close header/footer',
                _word.endHeaderFooterEdit,
                active: true,
              ),
          ]),
          _group('Text', <Widget>[
            _bigButton(Icons.toc, 'Contents', _insertToc),
            _bigButton(Icons.branding_watermark, 'Watermark', _watermark),
            _iconButton(
              Icons.calendar_today,
              'Date',
              () => _word.insertField(WmlFieldKind.date),
            ),
            _iconButton(
              Icons.schedule,
              'Time',
              () => _word.insertField(WmlFieldKind.time),
            ),
          ]),
          _group('Symbols', <Widget>[
            _iconButton(
              Icons.functions,
              'Page field',
              () => _word.insertField(WmlFieldKind.page),
            ),
            _iconButton(
              Icons.numbers,
              'Number of pages',
              () => _word.insertField(WmlFieldKind.numPages),
            ),
          ]),
        ]);
      case 2:
        return _withDividers(<Widget>[
          _group('Page Setup', <Widget>[
            _bigMenuButton(
              Icons.straighten,
              'Margins',
              <PopupMenuEntry<VoidCallback>>[
                _actionItem('Normal', () => _setMargins(WmlPageMargins.normal)),
                _actionItem('Narrow', () => _setMargins(WmlPageMargins.narrow)),
                _actionItem(
                  'Moderate',
                  () => _setMargins(WmlPageMargins.moderate),
                ),
                _actionItem('Wide', () => _setMargins(WmlPageMargins.wide)),
                const PopupMenuDivider(),
                _actionItem('Custom…', _customMargins),
              ],
            ),
            _bigMenuButton(
              Icons.crop_rotate,
              'Orientation',
              <PopupMenuEntry<VoidCallback>>[
                _actionItem('Portrait', () => _word.setPageLandscape(false)),
                _actionItem('Landscape', () => _word.setPageLandscape(true)),
              ],
            ),
            _bigMenuButton(
              Icons.description_outlined,
              'Size',
              <PopupMenuEntry<VoidCallback>>[
                _actionItem('A4', () => _word.setPageSize(WmlPageSize.a4())),
                _actionItem(
                  'Letter',
                  () => _word.setPageSize(WmlPageSize.letter()),
                ),
                _actionItem(
                  'Legal',
                  () => _word.setPageSize(WmlPageSize.legal()),
                ),
                _actionItem('A3', () => _word.setPageSize(WmlPageSize.a3())),
              ],
            ),
            _bigMenuButton(
              Icons.view_column_outlined,
              'Columns',
              <PopupMenuEntry<VoidCallback>>[
                _actionItem('One', () => _word.setSectionColumns(1)),
                _actionItem('Two', () => _word.setSectionColumns(2)),
                _actionItem('Three', () => _word.setSectionColumns(3)),
              ],
            ),
            _iconButton(Icons.format_list_numbered, 'Line numbers', () {
              _lineNumbers = !_lineNumbers;
              _word.setLineNumbers(_lineNumbers);
              _updateView(() {});
            }, active: _lineNumbers),
          ]),
          _group('Paragraph', <Widget>[
            _iconButton(
              Icons.format_indent_decrease,
              'Decrease indent',
              () => _nudgeIndent(-18),
            ),
            _iconButton(
              Icons.format_indent_increase,
              'Increase indent',
              () => _nudgeIndent(18),
            ),
            _lineSpacingControl(),
            _bigMenuButton(
              Icons.space_bar,
              'Spacing',
              <PopupMenuEntry<VoidCallback>>[
                _actionItem('Add 6 pt before', () => _spaceBefore(6)),
                _actionItem('Add 12 pt before', () => _spaceBefore(12)),
                _actionItem('Add 6 pt after', () => _spaceAfter(6)),
                _actionItem('Add 12 pt after', () => _spaceAfter(12)),
                const PopupMenuDivider(),
                _actionItem('Remove before', () => _spaceBefore(0)),
                _actionItem('Remove after', () => _spaceAfter(0)),
              ],
            ),
            _iconButton(
              Icons.format_clear,
              'Clear formatting',
              _clearWordFormat,
            ),
          ]),
          _group('Background', <Widget>[
            _bigButton(Icons.branding_watermark, 'Watermark', _watermark),
            _iconButton(
              Icons.format_color_fill,
              'Paragraph shading',
              _paragraphShading,
            ),
          ]),
        ]);
      case 3:
        return _withDividers(<Widget>[
          _group('Proofing', <Widget>[
            _bigButton(Icons.analytics_outlined, 'Word count', _wordCount),
            _bigButton(Icons.spellcheck, 'Spell check', _spellCheck),
            _bigButton(Icons.manage_search, 'German analysis', () {
              showOfficeSpacyAnalysisDialog(
                context,
                _word.document.paragraphs
                    .map((paragraph) => paragraph.text)
                    .join('\n'),
              );
            }),
          ]),
          _group('Comments', <Widget>[
            _bigButton(Icons.comment_outlined, 'New comment', _insertComment),
          ]),
          _group('Tracking', <Widget>[
            _bigButton(
              Icons.rate_review_outlined,
              'Review changes',
              () => _reviewWord(WordReviewTab.changes),
            ),
            _bigButton(
              Icons.compare_arrows,
              'Compare documents',
              () => _reviewWord(WordReviewTab.compare),
            ),
            _bigButton(
              Icons.track_changes,
              _trackChanges ? 'Tracking on' : 'Track changes',
              _toggleTrackChanges,
              active: _trackChanges,
              enabled: _canMutate,
            ),
          ]),
          _group('Protect', <Widget>[
            _bigButton(
              Icons.lock_outline,
              _wordProtected ? 'Protected' : 'Protect',
              _toggleProtect,
              active: _wordProtected,
              enabled: _canChangeProtection,
            ),
          ]),
          _group('Language', <Widget>[
            _iconButton(
              Icons.format_textdirection_l_to_r,
              'Left-to-right',
              () => _word.setParagraphDirection(rtl: false),
            ),
            _iconButton(
              Icons.format_textdirection_r_to_l,
              'Right-to-left',
              () => _word.setParagraphDirection(rtl: true),
            ),
          ]),
        ]);
      case 4:
        return _withDividers(<Widget>[
          _group('Show', <Widget>[
            _bigButton(
              Icons.straighten,
              widget.config.showRulers ? 'Hide rulers' : 'Show rulers',
              () => _setConfig(showRulers: !widget.config.showRulers),
              active: widget.config.showRulers,
            ),
            _bigButton(
              Icons.notes,
              widget.config.showNotesPane ? 'Hide footnotes' : 'Show footnotes',
              () => _setConfig(showNotesPane: !widget.config.showNotesPane),
              active: widget.config.showNotesPane,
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
              () => showOfficeShortcuts(context, 'word'),
            ),
            _bigButton(Icons.info_outline, 'About', _aboutEditor),
          ]),
        ]);
      default:
        return const <Widget>[];
    }
  }
}
