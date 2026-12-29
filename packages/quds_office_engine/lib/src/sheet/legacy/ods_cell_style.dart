import '../../xml/xml_node.dart';
import '../model/sml_table_formats.dart';
import '../model/sml_workbook.dart';
import '../styles/sml_styles.dart';

/// The look of cells in ODS files.
abstract final class OdsCellStyle {
  static const _fo =
      'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0';
  static const _style = 'urn:oasis:names:tc:opendocument:xmlns:style:1.0';

  /// What a protected sheet allows, with its name in ODS and in Excel files.
  static const permissions = [
    ('insert-columns', 'insertColumns'),
    ('insert-rows', 'insertRows'),
    ('delete-columns', 'deleteColumns'),
    ('delete-rows', 'deleteRows'),
    ('use-autofilter', 'autoFilter'),
    ('use-pivot', 'pivotTables'),
  ];
  static const selections = [
    ('select-protected-cells', 'selectLockedCells'),
    ('select-unprotected-cells', 'selectUnlockedCells'),
  ];

  /// Width in points and the ODF name of each line that Excel knows.
  static const _lines = {
    'hair': (0.05, 'solid'),
    'thin': (0.74, 'solid'),
    'medium': (1.76, 'solid'),
    'thick': (2.49, 'solid'),
    'double': (1.76, 'double-thin'),
    'dotted': (0.74, 'dotted'),
    'dashed': (0.74, 'dashed'),
    'mediumDashed': (1.76, 'dashed'),
    'dashDot': (0.74, 'dash-dot'),
    'mediumDashDot': (1.76, 'dash-dot'),
    'slantDashDot': (1.76, 'dash-dot'),
    'dashDotDot': (0.74, 'dash-dot-dot'),
    'mediumDashDotDot': (1.76, 'dash-dot-dot'),
  };

  /// Points for one level of indentation, which is as wide as three spaces.
  static const _indent = 7.5;

  static String _escape(String text) => text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  /// The properties of [cell] as elements of a `style:style`.
  static String write(
    SmlCell cell,
    SmlStyleSheet? styles, [
    SmlTableFormats? tables,
  ]) {
    final (col, row) = (cell.ref.col, cell.ref.row);
    final fill = cell.fillRgb.isEmpty
        ? tables?.fillAt(col, row) ?? ''
        : cell.fillRgb;
    final table = tables?.textOf(cell);
    final color = table != null && table.color.isNotEmpty
        ? table.color
        : cell.fontRgb;
    final index = cell.styleIndex;
    final box = StringBuffer();
    if (fill.isNotEmpty) {
      box.write(' fo:background-color="#${fill.toLowerCase()}"');
    }
    final lines = tables?.linesAt(col, row) ?? (top: '', bottom: '');
    final borders = {
      if (lines.top.isNotEmpty) 'top': (style: 'thin', color: lines.top),
      if (lines.bottom.isNotEmpty)
        'bottom': (style: 'thin', color: lines.bottom),
      ...?styles?.borderLinesAt(index),
    };
    if (cell.borderRgb.isNotEmpty) {
      final style = cell.borderWidth >= 2
          ? 'thick'
          : cell.borderWidth >= 1
          ? 'medium'
          : 'thin';
      for (final side in smlBorderSides) {
        borders[side] = (style: style, color: cell.borderRgb);
      }
    }
    for (final MapEntry(key: side, value: line) in borders.entries) {
      final (width, name) = _lines[line.style] ?? _lines['thin']!;
      final color = line.color.isEmpty ? '000000' : line.color.toLowerCase();
      box.write(' fo:border-$side="${width}pt $name #$color"');
      if (line.style == 'double') {
        // The inner line, the gap and the outer line.
        box.write(' style:border-line-width-$side="0.51pt 0.74pt 0.51pt"');
      }
    }
    final horizontal = styles?.isJustifiedAt(index) ?? false
        ? 'justify'
        : switch (cell.horizontalAlign) {
            SmlHAlign.left => 'start',
            SmlHAlign.center => 'center',
            SmlHAlign.right => 'end',
            SmlHAlign.general => null,
          };
    if (horizontal != null) box.write(' style:text-align-source="fix"');
    switch (styles?.verticalAlignAt(index)) {
      case SmlVAlign.top:
        box.write(' style:vertical-align="top"');
      case SmlVAlign.center:
        box.write(' style:vertical-align="middle"');
      case SmlVAlign.bottom:
        box.write(' style:vertical-align="bottom"');
      case null:
    }
    if (cell.wrapText ?? styles?.wrapAt(index) ?? false) {
      box.write(' fo:wrap-option="wrap"');
    }
    final angle = styles?.textRotationAt(index) ?? 0;
    if (angle != 0) box.write(' style:rotation-angle="${angle % 360}"');
    if (!cell.locked) box.write(' style:cell-protect="none"');

    final paragraph = StringBuffer();
    if (horizontal != null) paragraph.write(' fo:text-align="$horizontal"');
    final indent = styles?.indentationAt(index) ?? 0;
    if (indent > 0) paragraph.write(' fo:margin-left="${indent * _indent}pt"');

    final text = StringBuffer();
    if (color.isNotEmpty) {
      text.write(' fo:color="#${color.toLowerCase()}"');
    }
    // Arabic and Hebrew, and Chinese and Japanese, have their own properties.
    void font(String name, String value) {
      text.write(' fo:$name="$value"');
      for (final script in const ['asian', 'complex']) {
        text.write(' style:$name-$script="$value"');
      }
    }

    if (cell.fontFamily.isNotEmpty) {
      font('font-family', _escape(cell.fontFamily));
    }
    final size = cell.fontSize;
    font(
      'font-size',
      '${size == size.roundToDouble() ? size.round() : size}pt',
    );
    font('font-weight', table?.bold ?? cell.fontBold ? 'bold' : 'normal');
    font(
      'font-style',
      cell.fontItalic ?? styles?.italicAt(index) ?? false ? 'italic' : 'normal',
    );
    final underline = styles?.underlineAt(index) ?? 'none';
    if (underline != 'none') {
      text.write(
        ' style:text-underline-style="solid"'
        '${underline.startsWith('double') ? ' style:text-underline-type="double"' : ''}'
        ' style:text-underline-width="auto"'
        ' style:text-underline-color="font-color"',
      );
    }
    if (styles?.strikeAt(index) ?? false) {
      text.write(' style:text-line-through-style="solid"');
    }
    return [
      if (box.isNotEmpty) '<style:table-cell-properties$box/>',
      if (paragraph.isNotEmpty) '<style:paragraph-properties$paragraph/>',
      '<style:text-properties$text/>',
    ].join();
  }

  static String? _property(List<XmlElement> chain, String kind, String name) {
    for (final style in chain) {
      final value = style
          .firstChild(kind, namespaceUri: _style)
          ?.getAttribute(name, namespaceUri: _style);
      if (value != null) return value;
    }
    return null;
  }

  /// Whether cells of the style [chain], the nearest one first, are locked.
  static bool isLocked(List<XmlElement> chain) =>
      _property(chain, 'table-cell-properties', 'cell-protect') != 'none';

  static bool isItalic(List<XmlElement> chain) {
    for (final style in chain) {
      final value = style
          .firstChild('text-properties', namespaceUri: _style)
          ?.getAttribute('font-style', namespaceUri: _fo);
      if (value != null) return value == 'italic' || value == 'oblique';
    }
    return false;
  }

  static String underline(List<XmlElement> chain) {
    final style = _property(chain, 'text-properties', 'text-underline-style');
    if (style == null || style == 'none') return 'none';
    return _property(chain, 'text-properties', 'text-underline-type') ==
            'double'
        ? 'double'
        : 'single';
  }

  static bool isStruck(List<XmlElement> chain) {
    final style = _property(
      chain,
      'text-properties',
      'text-line-through-style',
    );
    return style != null && style != 'none';
  }

  /// Degrees from -90 to 90, as in Excel. Others do not stand upright there.
  static int rotation(List<XmlElement> chain) {
    final angle = double.tryParse(
      _property(
            chain,
            'table-cell-properties',
            'rotation-angle',
          )?.replaceFirst(RegExp(r'deg$'), '') ??
          '',
    );
    if (angle == null || !angle.isFinite) return 0;
    final turned = (angle.round() + 180) % 360 - 180;
    return turned.abs() <= 90 ? turned : 0;
  }

  static int indentation(List<XmlElement> chain) {
    for (final style in chain) {
      final value = style
          .firstChild('paragraph-properties', namespaceUri: _style)
          ?.getAttribute('margin-left', namespaceUri: _fo);
      if (value == null) continue;
      return (_points(value) ?? 0) ~/ (_indent - 0.5);
    }
    return 0;
  }

  static double? _points(String value) {
    final match = _width.firstMatch(value.trim());
    if (match == null) return null;
    return double.parse(match[1]!) *
        switch (match[2]) {
          'cm' => 72 / 2.54,
          'mm' => 72 / 25.4,
          'in' => 72,
          'pc' => 12,
          'px' => 0.75,
          _ => 1,
        };
  }

  static SmlVAlign? vertical(List<XmlElement> chain) =>
      switch (_property(chain, 'table-cell-properties', 'vertical-align')) {
        'top' => SmlVAlign.top,
        'middle' => SmlVAlign.center,
        'bottom' => SmlVAlign.bottom,
        _ => null,
      };

  static Map<String, SmlBorderLine> borders(List<XmlElement> chain) {
    final lines = <String, SmlBorderLine>{};
    for (final side in smlBorderSides) {
      for (final style in chain) {
        final box = style.firstChild(
          'table-cell-properties',
          namespaceUri: _style,
        );
        final value =
            box?.getAttribute('border-$side', namespaceUri: _fo) ??
            box?.getAttribute('border', namespaceUri: _fo);
        if (value == null) continue;
        if (_line(value) case final line?) lines[side] = line;
        break;
      }
    }
    return lines;
  }

  static final _width = RegExp(r'^([0-9]*\.?[0-9]+)(pt|cm|mm|in|pc|px)$');
  static final _color = RegExp(r'^#([0-9a-fA-F]{6})$');

  static SmlBorderLine? _line(String value) {
    var points = 0.74;
    var name = 'solid';
    var color = '000000';
    for (final part in value.trim().split(RegExp(r'\s+'))) {
      if (_points(part) case final width?) {
        points = width;
      } else if (_color.firstMatch(part) case final match?) {
        color = match[1]!.toUpperCase();
      } else {
        name = part;
      }
    }
    if (name == 'none' || name == 'hidden' || points == 0) return null;
    final thick = points >= 1.25;
    final style = switch (name) {
      'double' || 'double-thin' => 'double',
      'dotted' => 'dotted',
      'dashed' || 'fine-dashed' => thick ? 'mediumDashed' : 'dashed',
      'dash-dot' => thick ? 'mediumDashDot' : 'dashDot',
      'dash-dot-dot' => thick ? 'mediumDashDotDot' : 'dashDotDot',
      _ =>
        points >= 2.12
            ? 'thick'
            : thick
            ? 'medium'
            : points < 0.4
            ? 'hair'
            : 'thin',
    };
    return (style: style, color: color);
  }
}
