part of 'word_html_clipboard.dart';

const _htmlMaxColumns = 64;
const _htmlMaxRows = 1024;
const _omittedSlot = 'data-crispoffice-omitted';

typedef _HtmlRow = ({dom.Element element, bool header, int groupEnd});
typedef _HtmlCell = ({
  int row,
  int column,
  int rows,
  int columns,
  dom.Element element,
  bool omitted,
});
typedef _HtmlTablePlan = ({
  List<_HtmlRow> rows,
  List<List<_HtmlCell>> placements,
  int columns,
});

// A partial CF_HTML selection inside a table keeps the text-only traversal
// and does not synthesize rows beyond its EndFragment marker.
bool _hasTableFragmentEnd(dom.Element table) {
  final pending = <dom.Node>[table];
  var visited = 0;
  while (pending.isNotEmpty) {
    final node = pending.removeLast();
    if (++visited > 20000 ||
        node is dom.Comment && node.data == 'EndFragment') {
      return true;
    }
    pending.addAll(node.nodes);
  }
  return false;
}

_HtmlTablePlan? _planHtmlTable(_HtmlClipboard reader, dom.Element table) {
  final rows = <_HtmlRow>[];
  bool addGroup(List<dom.Element> candidates, {bool header = false}) {
    if (candidates.length > _htmlMaxRows - rows.length) return false;
    final visible = candidates
        .where(
          (row) =>
              !row.attributes.containsKey('hidden') &&
              !_HtmlClipboard._isHidden(reader._cssFor(row)),
        )
        .toList();
    final end = rows.length + visible.length;
    rows.addAll([
      for (final row in visible) (element: row, header: header, groupEnd: end),
    ]);
    return true;
  }

  final direct = <dom.Element>[];
  for (final child in table.children) {
    final tag = child.localName;
    if (tag == 'tr') {
      direct.add(child);
    } else if (tag == 'thead' || tag == 'tbody' || tag == 'tfoot') {
      if (!addGroup(direct)) return null;
      direct.clear();
      if (child.attributes.containsKey('hidden') ||
          _HtmlClipboard._isHidden(reader._cssFor(child))) {
        continue;
      }
      if (!addGroup(
        child.children.where((row) => row.localName == 'tr').toList(),
        header: tag == 'thead',
      )) {
        return null;
      }
    }
    if (rows.length + direct.length > _htmlMaxRows) return null;
  }
  if (!addGroup(direct) || rows.isEmpty) return null;

  final placements = <List<_HtmlCell>>[];
  final active = <_HtmlCell>[];
  var width = 0;
  for (final (row, group) in rows.indexed) {
    active.removeWhere((cell) => cell.row + cell.rows <= row);
    final placed = [...active];
    final occupied = List.filled(_htmlMaxColumns, false);
    for (final cell in active) {
      occupied.fillRange(cell.column, cell.column + cell.columns, true);
    }
    var column = 0;
    for (final element in group.element.children) {
      if ((element.localName != 'td' && element.localName != 'th') ||
          element.attributes.containsKey('hidden') ||
          _HtmlClipboard._isHidden(reader._cssFor(element))) {
        continue;
      }
      while (column < _htmlMaxColumns && occupied[column]) {
        column++;
      }
      final span = _htmlSpan(element.attributes['colspan'], _htmlMaxColumns);
      final rawRows = element.attributes['rowspan']?.trim();
      final height = rawRows == '0'
          ? group.groupEnd - row
          : _htmlSpan(rawRows, _htmlMaxRows).clamp(1, group.groupEnd - row);
      final end = column + span;
      if (end > _htmlMaxColumns) return null;
      for (var slot = column; slot < end; slot++) {
        if (occupied[slot]) return null;
        occupied[slot] = true;
      }
      final cell = (
        row: row,
        column: column,
        rows: height,
        columns: span,
        element: element,
        omitted:
            height == 1 &&
            element.attributes.containsKey(_omittedSlot) &&
            element.text.trim().isEmpty,
      );
      placed.add(cell);
      if (height > 1) active.add(cell);
      if (end > width) width = end;
      column = end;
    }
    if (placed.isEmpty) return null;
    placed.sort((a, b) => a.column.compareTo(b.column));
    placements.add(placed);
  }
  return (rows: rows, placements: placements, columns: width);
}

int _htmlSpan(String? raw, int limit) =>
    (int.tryParse(raw?.trim() ?? '') ?? 1).clamp(1, limit);

WmlTable _readHtmlTable(
  _HtmlClipboard reader,
  dom.Element table,
  _Style parent,
  Map<String, String> css,
  _HtmlTablePlan plan,
  int depth,
) {
  reader.flush();
  final style = reader._derive(table, parent, _withoutBackground(css));
  final tableWidth = _htmlWidth(css, table);
  final relativeWidth = _htmlPercent(css['width'] ?? table.attributes['width']);
  final widthBasis = tableWidth ?? (relativeWidth == null ? null : 1600.0);
  final columns = List<double?>.filled(plan.columns, null);
  var col = 0;
  for (final child in table.children) {
    final group = child.localName == 'colgroup';
    final definitions = group && child.children.isNotEmpty
        ? child.children
        : [child];
    for (final element in definitions) {
      if (element.localName != 'col' && element.localName != 'colgroup') {
        continue;
      }
      final size = _htmlWidth(
        reader._cssFor(element),
        element,
        basis: widthBasis,
      );
      for (
        var i = 0;
        i < _htmlSpan(element.attributes['span'], plan.columns) &&
            col < plan.columns;
        i++, col++
      ) {
        columns[col] = size;
      }
    }
  }

  final owners = <_HtmlCell, WmlTableCell>{};
  final rtl =
      (css['direction'] ?? table.attributes['dir'])?.toLowerCase() == 'rtl';
  final fallbackBorder =
      _htmlBorder(css['border']) ??
      ((int.tryParse(table.attributes['border'] ?? '') ?? 0) > 0
          ? const WmlCellBorder(style: 'single', width: .75)
          : null);
  final tableFill = _htmlFill(css, table);
  final rows = <WmlTableRow>[];
  for (final (index, row) in plan.rows.indexed) {
    final rowCss = reader._cssFor(row.element);
    final rowStyle = reader._derive(
      row.element,
      style,
      _withoutBackground(rowCss),
    );
    final rowFill = _htmlFill(rowCss, row.element);
    final placements = plan.placements[index];
    final cells = <WmlTableCell>[];
    var before = 0;
    var after = plan.columns;
    final real = placements.where((cell) => !cell.omitted).toList();
    if (real.isNotEmpty) {
      before = real.first.column;
      final last = real.last;
      after = last.column + last.columns;
    }
    var slot = before;
    for (final entry in real) {
      while (slot < entry.column) {
        cells.add(WordTable.emptyCell());
        slot++;
      }
      final previous = owners[entry];
      if (previous != null) {
        cells.add(
          WmlClone.cellOf(previous, blocks: [WmlParagraph()])
            ..vMerge = WmlVMerge.cont,
        );
      } else {
        final cellCss = reader._cssFor(entry.element);
        final width = _htmlWidth(cellCss, entry.element, basis: widthBasis);
        if (width != null) {
          for (var i = slot; i < slot + entry.columns; i++) {
            columns[i] ??= width / entry.columns;
          }
        }
        final cellStyle = reader._derive(
          entry.element,
          rowStyle,
          _withoutBackground(cellCss),
        );
        final start = reader.blocks.length;
        for (final node in entry.element.nodes) {
          reader.walk(node, cellStyle, depth + 1);
        }
        reader.flush();
        final blocks = reader.blocks.sublist(start);
        reader.blocks.removeRange(start, reader.blocks.length);
        final borders = {
          for (final edge in WmlCellEdge.values)
            edge: ?_htmlBorderFor(cellCss, edge.name) ?? fallbackBorder,
        };
        bool? visible(WmlCellEdge edge) {
          final style = borders[edge]?.style;
          return style == null ? null : style != 'nil' && style != 'none';
        }

        final cell = WmlTableCell(
          blocks: blocks.isEmpty
              ? [WmlParagraph(properties: cellStyle.$2.copy())]
              : blocks,
          gridSpan: entry.columns,
          vMerge: entry.rows > 1 ? WmlVMerge.restart : WmlVMerge.none,
          verticalAlignment: switch (cellCss['vertical-align'] ??
              entry.element.attributes['valign']) {
            'top' => WmlCellVerticalAlignment.top,
            'middle' => WmlCellVerticalAlignment.center,
            'bottom' => WmlCellVerticalAlignment.bottom,
            _ => null,
          },
          noWrap: cellCss['white-space'] == 'nowrap' ? true : null,
          padding: _htmlPadding(cellCss),
          fillColor: _htmlFill(cellCss, entry.element) ?? rowFill ?? tableFill,
          borderTop: visible(WmlCellEdge.top),
          borderRight: visible(WmlCellEdge.right),
          borderBottom: visible(WmlCellEdge.bottom),
          borderLeft: visible(WmlCellEdge.left),
          borders: borders,
        );
        cells.add(cell);
        if (entry.rows > 1) owners[entry] = cell;
      }
      slot += entry.columns;
    }
    while (slot < after) {
      cells.add(WordTable.emptyCell());
      slot++;
    }
    rows.add(
      WmlTableRow(
        cells: cells,
        gridBefore: before,
        gridAfter: plan.columns - after,
        repeatHeader: row.header,
        height: _htmlPoints(
          rowCss['height'] ?? row.element.attributes['height'],
          allowZero: false,
        ),
      ),
    );
  }
  final fallback = widthBasis == null ? 96.0 : widthBasis / plan.columns;
  return WmlTable(
    grid: [for (final width in columns) width ?? fallback],
    rows: rows,
    properties: WmlTableProps(
      rightToLeft: rtl,
      borders: false,
      separateCellBorders: css['border-collapse'] != 'collapse',
      fillColor: tableFill,
      preferredWidthPercent: relativeWidth,
    ),
  );
}

Map<String, String> _withoutBackground(Map<String, String> css) => {...css}
  ..remove('background')
  ..remove('background-color');

String? _htmlFill(Map<String, String> css, dom.Element element) =>
    wordClipboardColor(
      css['background-color'] ??
          css['background'] ??
          element.attributes['bgcolor'],
    );

double? _htmlWidth(
  Map<String, String> css,
  dom.Element element, {
  double? basis,
}) {
  final width = css['width'] ?? element.attributes['width'];
  final percent = _htmlPercent(width);
  return percent != null && basis != null
      ? basis * percent / 100
      : _htmlPoints(width, allowZero: false);
}

final _length = RegExp(r'^([0-9]+(?:\.[0-9]+)?|\.[0-9]+)(pt|px|in|cm|mm)?$');
double? _htmlPoints(String? raw, {bool allowZero = true}) {
  final match = _length.firstMatch(raw?.trim().toLowerCase() ?? '');
  if (match == null) return null;
  final value = double.tryParse(match[1]!);
  if (value == null || !value.isFinite || (!allowZero && value == 0)) {
    return null;
  }
  return (value *
          switch (match[2]) {
            'pt' => 1,
            'in' => 72,
            'cm' => 72 / 2.54,
            'mm' => 72 / 25.4,
            _ => .75,
          })
      .clamp(0, 4000);
}

double? _htmlPercent(String? raw) {
  final text = raw?.trim();
  if (text == null || !text.endsWith('%')) return null;
  final value = double.tryParse(text.substring(0, text.length - 1));
  return value != null && value > 0 && value <= 100 ? value : null;
}

WmlCellPadding? _htmlPadding(Map<String, String> css) {
  final values = (css['padding'] ?? '').trim().split(RegExp(r'\s+'));
  double? shorthand(int side) => values.length > 4
      ? null
      : _htmlPoints(
          values[side < values.length
              ? side
              : side % 2 < values.length
              ? side % 2
              : 0],
        );
  final top = _htmlPoints(css['padding-top']) ?? shorthand(0);
  final right = _htmlPoints(css['padding-right']) ?? shorthand(1);
  final bottom = _htmlPoints(css['padding-bottom']) ?? shorthand(2);
  final left = _htmlPoints(css['padding-left']) ?? shorthand(3);
  return top == null && right == null && bottom == null && left == null
      ? null
      : (top: top, right: right, bottom: bottom, left: left);
}

const _cssBorders = {
  'solid': 'single',
  'dotted': 'dotted',
  'dashed': 'dashed',
  'double': 'double',
  'none': 'nil',
  'hidden': 'nil',
};

WmlCellBorder? _htmlBorder(String? raw) =>
    _htmlBorderFor({'border': ?raw}, 'top');

WmlCellBorder? _htmlBorderFor(Map<String, String> css, String edge) {
  final tokens = RegExp(r'rgba?\([^)]*\)|[^\s]+')
      .allMatches((css['border-$edge'] ?? css['border'] ?? '').toLowerCase())
      .map((match) => match[0]!)
      .toList();
  final style =
      _cssBorders[css['border-$edge-style'] ?? css['border-style']] ??
      tokens.map((token) => _cssBorders[token]).whereType<String>().firstOrNull;
  final width =
      _htmlPoints(css['border-$edge-width'] ?? css['border-width']) ??
      tokens
          .map((token) => _htmlPoints(token))
          .whereType<double>()
          .firstOrNull ??
      .75;
  final color =
      wordClipboardColor(css['border-$edge-color'] ?? css['border-color']) ??
      tokens.map(wordClipboardColor).whereType<String>().firstOrNull;
  if (width == 0) return const WmlCellBorder(style: 'nil');
  if (style == null) return null;
  return WmlCellBorder(style: style, width: width, color: color);
}

/// Writes an inert, styled table for HTML clipboard consumers.
String? writeWordClipboardTableHtml(WmlTable table) {
  final output = StringBuffer('<html><body><!--StartFragment-->');
  if (!_writeHtmlTable(output, table, 0) ||
      output.length > wordClipboardLimit) {
    return null;
  }
  output.write('<!--EndFragment--></body></html>');
  return output.toString();
}

const _htmlEscape = HtmlEscape();
final _controlInHref = RegExp(r'[\x00-\x1f\x7f]');
final _cssFontName = RegExp(r'''^[^'"();{}<>\\\x00-\x1f]{1,128}$''');

String? _safeHtmlHref(String? value) {
  if (value == null || _controlInHref.hasMatch(value)) return null;
  final uri = Uri.tryParse(value);
  return uri != null &&
          (const {'http', 'https'}.contains(uri.scheme) && uri.hasAuthority ||
              uri.scheme == 'mailto' && uri.path.isNotEmpty)
      ? value
      : null;
}

String? _points(double? value) => value != null && value.isFinite && value >= 0
    ? '${value.clamp(0, 4000)}pt'
    : null;
String? _cssColor(String? value) {
  final color = wordClipboardColor(value);
  return color == null ? null : '#$color';
}

void _writeStyle(StringBuffer output, Map<String, String?> css) {
  final declarations = [
    for (final entry in css.entries)
      if (entry.value != null) '${entry.key}:${entry.value}',
  ];
  if (declarations.isNotEmpty) {
    output.write(' style="${_htmlEscape.convert(declarations.join(';'))}"');
  }
}

bool _writeHtmlTable(StringBuffer output, WmlTable table, int depth) {
  final count = WordTable.columnCount(table, includeOmitted: true);
  if (count < 1 ||
      count > _htmlMaxColumns ||
      depth > 16 ||
      table.rows.isEmpty ||
      table.rows.length > _htmlMaxRows) {
    return false;
  }

  final rtl = table.properties.rightToLeft;
  final percent = table.properties.preferredWidthPercent;
  final relative = percent != null && percent.isFinite && percent > 0;
  final widths = [
    for (var index = 0; index < count; index++)
      if (table.grid.elementAtOrNull(index) case final width?
          when width.isFinite && width > 0)
        width.clamp(1, 4000).toDouble()
      else
        96.0,
  ];
  final total = widths.reduce((a, b) => a + b);
  double spanWidth(int column, int span) =>
      widths.skip(column).take(span).fold(0.0, (a, b) => a + b);
  String attrWidth(double points) => relative
      ? '${(points / total * 100).toStringAsFixed(4)}%'
      : '${(points / .75).round()}';
  String cssWidth(double points) =>
      relative ? attrWidth(points) : '${points}pt';

  output.write(rtl ? '<table dir="rtl"' : '<table');
  final tableSize = relative ? '${percent.clamp(0, 100)}%' : '${total}pt';
  output.write(' width="${relative ? tableSize : attrWidth(total)}"');
  _writeStyle(output, {
    'border-collapse': table.properties.separateCellBorders
        ? 'separate'
        : 'collapse',
    'background-color': _cssColor(table.properties.fillColor),
    'width': tableSize,
  });
  output.write('><colgroup>');
  for (final width in widths) {
    output.write('<col width="${attrWidth(width)}"');
    _writeStyle(output, {'width': cssWidth(width)});
    output.write('>');
  }
  output.write('</colgroup>');

  final headers = WordTable.headerRowCount(table);
  final insets = WordTableRowInsets(table);
  for (final (rowIndex, row) in table.rows.indexed) {
    if (rowIndex == 0) output.write(headers > 0 ? '<thead>' : '<tbody>');
    if (rowIndex > 0 && rowIndex == headers) output.write('</thead><tbody>');
    output.write('<tr');
    _writeStyle(output, {'height': _points(row.height)});
    output.write('>');
    void omitted(int slot, int slots) {
      if (slots == 0) return;
      final width = spanWidth(slot, slots);
      output.write(
        '<td $_omittedSlot="1" colspan="$slots" width="${attrWidth(width)}"></td>',
      );
    }

    var column = WordTable.omittedBefore(row);
    omitted(0, column);
    for (final cell in row.cells) {
      final span = WordTable.spanOf(cell);
      if (column + span > count) return false;
      if (cell.vMerge != WmlVMerge.cont) {
        final tag = rowIndex < headers ? 'th' : 'td';
        final width = spanWidth(column, span);
        output.write('<$tag width="${attrWidth(width)}"');
        if (span > 1) output.write(' colspan="$span"');
        if (cell.vMerge == WmlVMerge.restart) {
          var end = rowIndex + 1;
          while (end < table.rows.length) {
            final next = table.rows[end];
            final nextColumn = column - WordTable.omittedBefore(next);
            final cellIndex = WordTable.cellIndexAtGrid(next, nextColumn);
            if (cellIndex == null ||
                WordTable.gridStart(next, cellIndex) != nextColumn ||
                next.cells[cellIndex].vMerge != WmlVMerge.cont ||
                WordTable.spanOf(next.cells[cellIndex]) != span) {
              break;
            }
            end++;
          }
          if (end > rowIndex + 1) output.write(' rowspan="${end - rowIndex}"');
        }
        final padding = cell.resolveInsets(
          insets.at(rowIndex),
          rightToLeft: rtl,
        );
        _writeStyle(output, {
          'width': cssWidth(width),
          'background-color': _cssColor(
            cell.fillColor ?? table.properties.fillColor,
          ),
          'vertical-align': switch (cell.verticalAlignment) {
            WmlCellVerticalAlignment.top => 'top',
            WmlCellVerticalAlignment.center => 'middle',
            WmlCellVerticalAlignment.bottom => 'bottom',
            _ => null,
          },
          'white-space': cell.noWrap == true ? 'nowrap' : null,
          'padding-top': _points(padding.top),
          'padding-right': _points(padding.right),
          'padding-bottom': _points(padding.bottom),
          'padding-left': _points(padding.left),
          for (final (edge, enabled) in [
            (WmlCellEdge.top, cell.borderTop),
            (WmlCellEdge.right, cell.borderRight),
            (WmlCellEdge.bottom, cell.borderBottom),
            (WmlCellEdge.left, cell.borderLeft),
          ])
            'border-${edge.name}': _writeHtmlBorder(
              cell.borders[edge],
              enabled,
              table.properties,
            ),
        });
        output.write('>');
        for (final block in WordTree.visibleBlocks(cell.blocks)) {
          if (block is WmlParagraph) {
            _writeHtmlParagraph(output, block);
          } else if (block is WmlTable) {
            if (!_writeHtmlTable(output, block, depth + 1)) return false;
          } else if (block is WmlVisual && block.visual.title.isNotEmpty) {
            output.write(_htmlEscape.convert(block.visual.title));
          }
          if (output.length > wordClipboardLimit) return false;
        }
        output.write('</$tag>');
      }
      column += span;
    }
    omitted(column, count - column);
    output.write('</tr>');
  }
  output.write(
    headers == table.rows.length ? '</thead></table>' : '</tbody></table>',
  );
  return true;
}

String? _writeHtmlBorder(
  WmlCellBorder? ink,
  bool? enabled,
  WmlTableProps props,
) {
  if (enabled == false || ink?.style == 'nil' || ink?.style == 'none') {
    return 'none';
  }
  if (!(enabled ?? props.borders) && ink == null) return null;
  final style = switch (ink?.style ?? props.borderStyle) {
    'dotted' => 'dotted',
    'dashed' || 'dashSmallGap' => 'dashed',
    'double' => 'double',
    _ => 'solid',
  };
  final width = _points(ink?.width ?? props.borderWidth) ?? '0.5pt';
  final color = _cssColor(ink?.color ?? props.borderColor) ?? '#000000';
  return '$width $style $color';
}

final _htmlManualLineBreak = RegExp(r'\r\n?|\n');

void _writeHtmlParagraph(StringBuffer output, WmlParagraph paragraph) {
  final props = paragraph.properties;
  output.write(props.rightToLeft == true ? '<p dir="rtl"' : '<p');
  _writeStyle(output, {
    'margin': '0',
    'text-align': props.explicitJustification
        ? (props.justification == WmlJustification.distributed
              ? 'justify'
              : props.justification.name)
        : null,
    'white-space': 'pre-wrap',
  });
  output.write('>');
  for (final inline in paragraph.inlines) {
    if (inline is WmlBreak && inline is! WmlRun) {
      output.write('<br>');
    } else if (inline is WmlRun && inline.text.isNotEmpty) {
      final props = inline.properties;
      final href = _safeHtmlHref(inline.hyperlink?.url);
      if (href != null) output.write('<a href="${_htmlEscape.convert(href)}">');
      output.write('<span');
      final decorations = [
        if (props.underline != WmlUnderline.none) 'underline',
        if (props.strike) 'line-through',
      ];
      final font = props.asciiFont;
      _writeStyle(output, {
        'font-weight': props.bold ? 'bold' : null,
        'font-style': props.italic ? 'italic' : null,
        'text-decoration': decorations.isEmpty ? null : decorations.join(' '),
        'font-size': _points(props.fontSizePoints),
        'font-family': _cssFontName.hasMatch(font) ? "'$font'" : null,
        'color': _cssColor(props.color),
        'background-color': _cssColor(props.highlight),
        'vertical-align': switch (props.vertAlign) {
          WmlVertAlign.superscript => 'super',
          WmlVertAlign.subscript => 'sub',
          _ => null,
        },
      });
      final text = _htmlEscape
          .convert(inline.text)
          .replaceAll(_htmlManualLineBreak, '<br>');
      output.write('>$text</span>');
      if (href != null) output.write('</a>');
    }
  }
  output.write('</p>');
}
