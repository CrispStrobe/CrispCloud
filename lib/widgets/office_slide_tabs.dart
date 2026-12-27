part of 'office_editor_ribbon.dart';

extension _SlideTabs on OfficeEditorRibbonState {
  // ---------------------------------------------------------------------------
  // Slide tabs
  // ---------------------------------------------------------------------------

  PmlShape? get _shape => _slides.selected;

  List<Widget> _slideTab(int tab, ThemeData theme) {
    switch (tab) {
      case 0:
        return _withDividers(<Widget>[
          _group('Clipboard', <Widget>[
            _bigButton(Icons.content_paste, 'Paste', _paste),
            _bigButton(Icons.cut, 'Cut', _cut),
            _bigButton(Icons.copy, 'Copy', _copy),
            _bigButton(Icons.select_all, 'Select all', _selectAll),
          ]),
          _group('Slides', <Widget>[
            _bigButton(Icons.add_box_outlined, 'New slide', _slideNew),
            _bigButton(Icons.copy_all_outlined, 'Duplicate', _slideDuplicate),
            _bigButton(
              Icons.delete_outline,
              'Delete',
              _slideDelete,
              enabled: _canMutate && !_slideDeletePending,
            ),
          ]),
          _group('Font', <Widget>[
            _slideFontSizeDropdown(),
            _colorButton(
              Icons.format_color_text,
              'Text color',
              _shape?.textColor ?? '',
              _slideTextColorValue,
            ),
            _colorButton(
              Icons.format_color_fill,
              'Shape fill',
              _shape?.fillColor ?? '',
              _slideFillValue,
              allowNone: true,
            ),
            _iconButton(
              Icons.format_align_left,
              'Align left',
              () => _slideAlign(PmlTextAlign.left),
              active: _shape?.textAlign == PmlTextAlign.left,
            ),
            _iconButton(
              Icons.format_align_center,
              'Align center',
              () => _slideAlign(PmlTextAlign.center),
              active: _shape?.textAlign == PmlTextAlign.center,
            ),
            _iconButton(
              Icons.format_align_right,
              'Align right',
              () => _slideAlign(PmlTextAlign.right),
              active: _shape?.textAlign == PmlTextAlign.right,
            ),
            _iconButton(
              Icons.format_align_justify,
              'Justify',
              () => _slideAlign(PmlTextAlign.justify),
              active: _shape?.textAlign == PmlTextAlign.justify,
            ),
          ]),
          _group('Drawing', <Widget>[
            _bigButton(Icons.text_fields, 'Text box', _slideTextBox),
            _iconButton(
              Icons.crop_square,
              'Rectangle',
              () => _slideAddShape(PmlShapePreset.rect),
            ),
            _iconButton(
              Icons.circle_outlined,
              'Ellipse',
              () => _slideAddShape(PmlShapePreset.ellipse),
            ),
            _iconButton(
              Icons.horizontal_rule,
              'Line',
              () => _slideAddShape(PmlShapePreset.connector),
            ),
            _iconButton(Icons.table_chart, 'Table', _slideInsertTable),
          ]),
          _group('Arrange', <Widget>[
            _bigMenuButton(
              Icons.align_horizontal_center,
              'Align',
              <PopupMenuEntry<VoidCallback>>[
                _actionItem(
                  'Align left',
                  () => _slides.alignShapes(PmlAlignAxis.left),
                ),
                _actionItem(
                  'Align center',
                  () => _slides.alignShapes(PmlAlignAxis.center),
                ),
                _actionItem(
                  'Align right',
                  () => _slides.alignShapes(PmlAlignAxis.right),
                ),
                _actionItem(
                  'Align top',
                  () => _slides.alignShapes(PmlAlignAxis.top),
                ),
                _actionItem(
                  'Align middle',
                  () => _slides.alignShapes(PmlAlignAxis.middle),
                ),
                _actionItem(
                  'Align bottom',
                  () => _slides.alignShapes(PmlAlignAxis.bottom),
                ),
                const PopupMenuDivider(),
                _actionItem(
                  'Distribute horizontally',
                  () => _slides.distributeShapes(horizontal: true),
                ),
                _actionItem(
                  'Distribute vertically',
                  () => _slides.distributeShapes(horizontal: false),
                ),
              ],
            ),
            _iconButton(
              Icons.flip_to_front,
              'Bring forward',
              () => _slides.reorderSelected(forward: true),
            ),
            _iconButton(
              Icons.flip_to_back,
              'Send backward',
              () => _slides.reorderSelected(forward: false),
            ),
            _iconButton(
              Icons.workspaces_outline,
              'Group',
              () => _slides.groupShapes(),
            ),
            _iconButton(
              Icons.workspaces,
              'Ungroup',
              () => _slides.ungroupShapes(),
            ),
            _iconButton(
              Icons.delete_outline,
              'Delete shape',
              _slides.deleteSelectedShape,
              enabled: _shape != null,
            ),
          ]),
          _group('Editing', <Widget>[
            _iconButton(Icons.search, 'Find (Ctrl+F)', widget.onFind),
            _iconButton(Icons.notes, 'Speaker notes', _slideNotes),
          ]),
        ]);
      case 1:
        return _withDividers(<Widget>[
          _group('Slides', <Widget>[
            _bigButton(Icons.add_box_outlined, 'New slide', _slideNew),
            _bigButton(Icons.copy_all_outlined, 'Duplicate', _slideDuplicate),
            _bigButton(
              Icons.delete_outline,
              'Delete',
              _slideDelete,
              enabled: _canMutate && !_slideDeletePending,
            ),
            _bigButton(Icons.notes, 'Notes', _slideNotes),
          ]),
          _group('Text', <Widget>[
            _bigButton(Icons.text_fields, 'Text box', _slideTextBox),
          ]),
          _group('Shapes', <Widget>[
            _bigMenuButton(
              Icons.category_outlined,
              'Shapes',
              <PopupMenuEntry<VoidCallback>>[
                _actionItem(
                  'Rectangle',
                  () => _slideAddShape(PmlShapePreset.rect),
                ),
                _actionItem(
                  'Rounded rectangle',
                  () => _slideAddShape(PmlShapePreset.roundRect),
                ),
                _actionItem(
                  'Ellipse',
                  () => _slideAddShape(PmlShapePreset.ellipse),
                ),
                _actionItem(
                  'Triangle',
                  () => _slideAddShape(PmlShapePreset.triangle),
                ),
                _actionItem(
                  'Line',
                  () => _slideAddShape(PmlShapePreset.connector),
                ),
              ],
            ),
            _bigButton(Icons.table_chart, 'Table', _slideInsertTable),
          ]),
          _group('Media', <Widget>[
            _bigButton(Icons.image_outlined, 'Picture', _slideInsertPicture),
            _bigButton(Icons.slideshow, 'Slide show', _slideShowFromStart),
          ]),
        ]);
      case 2:
        return _withDividers(<Widget>[
          _group('Background', <Widget>[
            _bigButton(Icons.wallpaper, 'Background', _slideBackground),
            _bigButton(Icons.format_color_fill, 'Shape fill', _slideFill),
            _bigButton(Icons.format_color_text, 'Text color', _slideTextColor),
          ]),
          _group('Text', <Widget>[
            _slideFontSizeDropdown(),
            _iconButton(
              Icons.format_align_left,
              'Align left',
              () => _slideAlign(PmlTextAlign.left),
            ),
            _iconButton(
              Icons.format_align_center,
              'Align center',
              () => _slideAlign(PmlTextAlign.center),
            ),
            _iconButton(
              Icons.format_align_right,
              'Align right',
              () => _slideAlign(PmlTextAlign.right),
            ),
            _iconButton(
              Icons.format_align_justify,
              'Justify',
              () => _slideAlign(PmlTextAlign.justify),
            ),
          ]),
          _group('Theme', <Widget>[
            _bigMenuButton(
              Icons.palette_outlined,
              'Colors',
              <PopupMenuEntry<VoidCallback>>[
                _actionItem('Blue', () => _applySlidePalette('4472C4')),
                _actionItem('Red', () => _applySlidePalette('C00000')),
                _actionItem('Green', () => _applySlidePalette('217346')),
                _actionItem('Dark', () => _applySlidePalette('1F1F1F')),
              ],
            ),
          ]),
        ]);
      case 3:
        final PmlSlideTransition transition = _slides.slide.transition;
        return _withDividers(<Widget>[
          _group('Transition', <Widget>[
            _label('Effect'),
            _transitionDropdown(transition.kind, transition.durationMs),
            _label('Duration'),
            _smallDropdown<int>(
              value: transition.durationMs,
              items: const <int>[300, 500, 700, 1000, 1500, 2000],
              label: (int value) => '${value}ms',
              onChanged: (int value) {
                _applyTransition(transition.kind, value);
              },
            ),
            _iconButton(Icons.select_all, 'Apply to all slides', () {
              _updateView(() => _transitionAll = !_transitionAll);
              _applyTransition(
                transition.kind,
                transition.durationMs,
                applyToAll: _transitionAll,
              );
            }, active: _transitionAll),
            _iconButton(
              Icons.play_arrow,
              'Preview transition',
              () => _slides.setSlideTransition(
                PmlSlideTransition(
                  kind: transition.kind,
                  durationMs: transition.durationMs,
                ),
                preview: true,
              ),
            ),
          ]),
          _group('Slide Show', <Widget>[
            _bigButton(
              Icons.play_circle_outline,
              'From start',
              _slideShowFromStart,
            ),
            _bigButton(Icons.play_arrow, 'From current', _slideShowFromCurrent),
            _bigButton(Icons.stop_circle_outlined, 'End show', _slides.endShow),
          ]),
        ]);
      case 4:
        return _withDividers(<Widget>[
          _group('Animation', <Widget>[
            _bigMenuButton(Icons.animation, 'Add', <
              PopupMenuEntry<VoidCallback>
            >[
              _actionItem(
                'Appear',
                () => _slideAddAnimation(PmlAnimPreset.appear),
              ),
              _actionItem('Fade', () => _slideAddAnimation(PmlAnimPreset.fade)),
              _actionItem(
                'Fly in',
                () => _slideAddAnimation(PmlAnimPreset.flyIn),
              ),
              _actionItem(
                'Float in',
                () => _slideAddAnimation(PmlAnimPreset.floatIn),
              ),
              _actionItem('Zoom', () => _slideAddAnimation(PmlAnimPreset.zoom)),
              _actionItem(
                'Bounce',
                () => _slideAddAnimation(PmlAnimPreset.bounce),
              ),
              _actionItem(
                'Pulse',
                () => _slideAddAnimation(PmlAnimPreset.pulse),
              ),
            ]),
            _bigButton(Icons.play_arrow, 'Preview', _slidePreviewAnimation),
            _bigButton(Icons.delete_outline, 'Remove', _slideRemoveAnimation),
          ]),
          _group('Animation Pane', <Widget>[
            _bigButton(
              Icons.keyboard_arrow_up,
              'Previous animation',
              _slidePreviousAnimation,
              enabled: _hasAnimation,
            ),
            _bigButton(
              Icons.keyboard_arrow_down,
              'Next animation',
              _slideNextAnimation,
              enabled: _selectedAnimation != null,
            ),
            _iconButton(
              Icons.play_circle_outline,
              'Loop preview',
              _slidePreviewAnimation,
              enabled: _selectedAnimation != null,
            ),
          ]),
          _group('Transition', <Widget>[
            _bigButton(
              Icons.swap_horiz,
              'Transitions',
              () => _updateView(() => _tab = 3),
            ),
          ]),
        ]);
      case 5:
        return _withDividers(<Widget>[
          _group('Start Slide Show', <Widget>[
            _bigButton(
              Icons.play_circle_outline,
              'From beginning',
              _slideShowFromStart,
            ),
            _bigButton(Icons.play_arrow, 'From current', _slideShowFromCurrent),
            _bigButton(Icons.stop_circle_outlined, 'End show', _slides.endShow),
          ]),
          _group('Options', <Widget>[
            _iconButton(Icons.skip_previous, 'Previous slide', _slidePrevious),
            _iconButton(Icons.skip_next, 'Next slide', _slideNext),
            _iconButton(Icons.notes, 'Speaker notes', _slideNotes),
          ]),
        ]);
      case 6:
        return _withDividers(<Widget>[
          _group('Notes', <Widget>[
            _bigButton(Icons.notes, 'Speaker notes', _slideNotes),
            _bigButton(Icons.analytics_outlined, 'Statistics', _wordCount),
          ]),
          _group('Slides', <Widget>[
            _bigButton(Icons.visibility, 'Show/hide slide', _slideToggleHidden),
            _bigButton(Icons.content_copy, 'Duplicate', _slideDuplicate),
          ]),
          _group('Help', <Widget>[
            _bigButton(
              Icons.keyboard_outlined,
              'Shortcuts',
              () => showOfficeShortcuts(context, 'slides'),
            ),
            _bigButton(Icons.info_outline, 'About', _aboutEditor),
          ]),
        ]);
      default:
        return const <Widget>[];
    }
  }
}
