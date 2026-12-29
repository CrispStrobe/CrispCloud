import 'dart:math' as math;

import '../../slide/shapes/preset_paths.dart';
import '../../visual/drawing_line_style.dart';
import '../../visual/drawingml_visual_io.dart';
import '../../visual/office_visual.dart';
import '../../xml/xml_node.dart';
import '../model/sml_workbook.dart';
import '../serial/shape_anchor.dart';
import '../shared_strings.dart';
import 'ods_shape_path.dart';

/// A text box, an arrow or another shape on an OpenDocument sheet.
class OdsShape {
  OdsShape._({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.order,
    required this._write,
    required this.degrees,
  });

  /// The place in the cell, or on the sheet, before it is turned, in pixels.
  final double x;
  final double y;
  final double width;
  final double height;

  /// How far it is turned clockwise.
  final double degrees;

  /// Its place among the shapes, pictures and charts of the sheet.
  final int? order;

  final String Function(
    int id,
    SmlDrawingMarker start,
    SmlDrawingMarker end,
    double width,
    double height,
  )
  _write;

  /// The anchor for a [sheet], where the cell of the shape begins at [left]
  /// and [top].
  String anchor(int id, SmlWorksheet sheet, double left, double top) {
    var (x, y, w, h) = (left + this.x, top + this.y, width, height);
    if (degrees % 180 >= 45 && degrees % 180 < 135) {
      // Its cells are those that it covers.
      (x, y, w, h) = (x + (w - h) / 2, y + (h - w) / 2, h, w);
    }
    SmlDrawingMarker at(double x, double y) {
      final (px, py) = (math.max(0.0, x), math.max(0.0, y));
      final (col, row) = (sheet.columnAt(px), sheet.rowAt(py));
      return (
        col: col,
        row: row,
        colEmu: DrawingmlVisualIo.pixelsToEmu(px - sheet.columnLeft(col)),
        rowEmu: DrawingmlVisualIo.pixelsToEmu(py - sheet.rowTop(row)),
      );
    }

    return _write(id, at(x, y), at(x + w, y + h), w, h);
  }
}

/// Reads the shapes of OpenDocument sheets.
class OdsShapes {
  /// The [styles] have keys such as `graphic:gr1`, and `graphic:` for what
  /// goes without saying; [fonts] are the families by their names. The [roots]
  /// are those of the documents, for their gradients and dashes.
  OdsShapes(this._styles, this._fonts, Iterable<XmlElement> roots) {
    for (final root in roots) {
      final named = root.firstChild('styles', namespaceUri: _office);
      for (final node in named?.childElements ?? const <XmlElement>[]) {
        if (node.namespaceUri != draw) continue;
        final name = node.getAttribute('name', namespaceUri: draw);
        if (name != null) _definitions['${node.localName}:$name'] = node;
      }
    }
  }

  static const _office = 'urn:oasis:names:tc:opendocument:xmlns:office:1.0';
  static const _text = 'urn:oasis:names:tc:opendocument:xmlns:text:1.0';
  static const draw = 'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0';
  static const _svg =
      'urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0';

  final Map<String, XmlElement> _styles;
  final Map<String, String> _fonts;
  final _definitions = <String, XmlElement>{};
  var _count = 0;
  var _letters = 0;

  /// The shapes in [parent], which is a cell or the list of a sheet, also those
  /// in groups. Those of a cell move with it.
  List<OdsShape> read(XmlElement parent, {required bool inCell}) {
    final shapes = <OdsShape>[];
    void visit(XmlElement parent, int? order, int depth) {
      for (final node in parent.childElements) {
        if (node.namespaceUri != draw || depth > 32) continue;
        final own =
            int.tryParse(_attribute(node, 'z-index', draw) ?? '') ?? order;
        if (node.localName == 'g' || node.localName == 'a') {
          visit(node, own, depth + 1);
        } else if (_count < 5000) {
          final shape = _read(node, own, inCell: inCell);
          if (shape == null) continue;
          _count++;
          shapes.add(shape);
        }
      }
    }

    visit(parent, null, 0);
    return shapes;
  }

  static String? _attribute(XmlElement node, String name, String namespace) =>
      node.getAttribute(name, namespaceUri: namespace);

  /// A length in pixels, which can be negative.
  static double? length(String? raw) {
    final match = _length.firstMatch(raw ?? '');
    if (match == null) return null;
    final value = double.tryParse(match[1]!);
    return value == null
        ? null
        : value *
              switch (match[2]) {
                'cm' => 96 / 2.54,
                'mm' => 96 / 25.4,
                'in' => 96,
                'pc' => 16,
                'px' || null => 1,
                _ => 96 / 72,
              };
  }

  static final _length = RegExp(
    r'^\s*([-+]?[0-9]*\.?[0-9]+(?:[eE][-+]?[0-9]+)?)\s*(cm|mm|in|pt|pc|px)?\s*$',
  );

  OdsShape? _read(XmlElement node, int? order, {required bool inCell}) {
    final kind = node.localName;
    final box = kind == 'frame'
        ? node.firstChild('text-box', namespaceUri: draw)
        : null;
    if (kind == 'frame' && box == null) return null;
    double at(String name) => length(_attribute(node, name, _svg)) ?? 0;
    var (x, y, w, h) = (at('x'), at('y'), at('width'), at('height'));
    var degrees = 0.0;
    var (flipH, flipV) = (false, false);
    String? preset;
    var guides = const <String, int>{};
    ShapeOutline? outline;
    var connector = false;
    final look = _Look(_chain('graphic', _attribute(node, 'style-name', draw)));
    final stroked =
        (look.of('graphic', 'stroke') ?? (box == null ? 'solid' : 'none')) !=
        'none';
    var filled =
        (look.of('graphic', 'fill') ?? (box == null ? 'solid' : 'none')) !=
        'none';

    ShapeOutline? inViewBox(List<ShapeOutlinePart>? parts) {
      if (parts == null) return null;
      final view = _viewBox(node);
      return (
        width: view == null || view.width <= 0 ? w * 2540 / 96 : view.width,
        height: view == null || view.height <= 0 ? h * 2540 / 96 : view.height,
        parts: parts,
      );
    }

    switch (kind) {
      case 'frame' || 'caption':
        preset = 'rect';
      case 'rect':
        final corner = length(_attribute(node, 'corner-radius', draw)) ?? 0;
        final side = math.min(w, h);
        preset = corner > 0 && side > 0 ? 'roundRect' : 'rect';
        if (preset == 'roundRect') {
          guides = {'adj': (corner / side * 100000).round().clamp(0, 50000)};
        }
      case 'ellipse' || 'circle':
        if (kind == 'circle' && w == 0) {
          final radius = at('r');
          (x, y) = (at('cx') - radius, at('cy') - radius);
          (w, h) = (2 * radius, 2 * radius);
        }
        preset = switch (_attribute(node, 'kind', draw)) {
          'section' => 'pie',
          'cut' => 'chord',
          'arc' => 'arc',
          _ => 'ellipse',
        };
        if (preset != 'ellipse') {
          // These go the other way around.
          int angle(String name) =>
              ((-(double.tryParse(_attribute(node, name, draw) ?? '') ?? 0) %
                          360) *
                      60000)
                  .round();
          guides = {'adj1': angle('end-angle'), 'adj2': angle('start-angle')};
        }
      case 'line' || 'connector' || 'measure':
        final (x1, y1, x2, y2) = (at('x1'), at('y1'), at('x2'), at('y2'));
        (x, y) = (math.min(x1, x2), math.min(y1, y2));
        (w, h) = ((x2 - x1).abs(), (y2 - y1).abs());
        final own =
            kind == 'connector' && _attribute(node, 'type', draw) != 'line'
            ? OdsShapePath.svg(_attribute(node, 'd', _svg) ?? '', filled: false)
            : null;
        if (own == null) {
          (flipH, flipV) = (x2 < x1, y2 < y1);
          connector = true;
          preset = kind == 'connector' ? 'straightConnector1' : 'line';
        } else {
          // It counts in hundredths of a millimeter, from anywhere.
          final (:left, :top, :right, :bottom, :first) = _bounds(own);
          const unit = 96 / 2540;
          (x, y) = (
            x1 + (left - first.$1) * unit,
            y1 + (top - first.$2) * unit,
          );
          (w, h) = ((right - left) * unit, (bottom - top) * unit);
          outline = _moved(own, left, top, right - left, bottom - top);
        }
        filled = false;
      case 'polyline' || 'polygon':
        outline = inViewBox(
          OdsShapePath.points(
            _attribute(node, 'points', draw) ?? '',
            closed: kind == 'polygon',
          ),
        );
        if (kind == 'polyline') filled = false;
      case 'path':
        outline = inViewBox(
          OdsShapePath.svg(_attribute(node, 'd', _svg) ?? '', filled: filled),
        );
      case 'custom-shape':
        final geometry = node.firstChild(
          'enhanced-geometry',
          namespaceUri: draw,
        );
        if (geometry == null) {
          preset = 'rect';
          break;
        }
        flipH = _attribute(geometry, 'mirror-horizontal', draw) == 'true';
        flipV = _attribute(geometry, 'mirror-vertical', draw) == 'true';
        final type = _attribute(geometry, 'type', draw) ?? '';
        final modifiers = [
          for (final word
              in (_attribute(geometry, 'modifiers', draw) ?? '').split(
                RegExp(r'\s+'),
              ))
            if (word.isNotEmpty) double.tryParse(word) ?? 0,
        ];
        if (_newPreset(type) case final name?) {
          preset = name;
          guides = _guides(name, modifiers);
          break;
        }
        preset = _plain[type];
        if (preset != null) break;
        outline = _enhanced(
          geometry,
          modifiers,
          w,
          h,
          stroked: stroked,
          filled: filled,
        );
        if (outline == null) {
          preset = _old[type] ?? 'rect';
          if (type == 'trapezoid') flipV = !flipV;
        }
      default:
        return null;
    }
    if (preset == null && outline == null) return null;
    if (w < 0 || h < 0 || w == 0 && h == 0 || !(x + y + w + h).isFinite) {
      return null;
    }
    if (_attribute(node, 'transform', draw) case final transform?) {
      final (:angle, :move) = _transform(transform);
      // The middle stays where it comes to be.
      final (sin, cos) = (math.sin(angle), math.cos(angle));
      final (cx, cy) = (x + w / 2, y + h / 2);
      final to = (
        cx * cos + cy * sin + move.$1,
        -cx * sin + cy * cos + move.$2,
      );
      (x, y) = (to.$1 - w / 2, to.$2 - h / 2);
      degrees = (-angle * 180 / math.pi) % 360;
      if (degrees < 0.01 || degrees > 359.99) degrees = 0;
    }
    final line = connector || kind == 'polyline' || outline != null && !filled;
    final name = _attribute(node, 'name', draw) ?? '';
    final words = {
      for (final child in node.childElements)
        if (child.namespaceUri == _svg) child.localName: child.text.trim(),
    };
    final text = _paragraphs(
      box ?? node,
      look,
      _attribute(node, 'text-style-name', draw),
      centered:
          kind == 'custom-shape' &&
          look.of('graphic', 'wrap-option') == 'no-wrap' &&
          !const {
            'left',
            'right',
          }.contains(look.of('graphic', 'textarea-horizontal-align')),
    );
    final lines = text.any((paragraph) => paragraph.parts.isNotEmpty)
        ? text
        : const <ShapeParagraph>[];
    if (box != null && !stroked && !filled && lines.isEmpty) return null;
    // Sheets from right to left count from the other side.
    if (!inCell && x < 0 && x + w <= 0) x = -(x + w);
    return OdsShape._(
      x: x,
      y: y,
      width: w,
      height: h,
      degrees: degrees,
      order: order,
      write: (id, start, end, width, height) => ShapeAnchor.write(
        id: id,
        name: name,
        description: words['desc'] ?? words['title'] ?? '',
        start: start,
        end: end,
        width: width,
        height: height,
        moves: !inCell
            ? 'absolute'
            : node.attributes.any((a) => a.localName == 'end-cell-address')
            ? 'twoCell'
            : 'oneCell',
        prints: look.of('graphic', 'print-content') != 'false',
        textBox: box != null,
        connector: connector,
        degrees: degrees,
        flipH: flipH,
        flipV: flipV,
        look: (a, _, _) {
          if (outline != null) {
            ShapeAnchor.outline(a, outline);
          } else {
            ShapeAnchor.preset(a, preset!, guides);
          }
          if (!line) _writeFill(a, look, filled);
          _writeLine(a, look, stroked, ends: line);
        },
        body: _body(look, box: box != null, custom: kind == 'custom-shape'),
        text: lines,
      ),
    );
  }

  static math.Rectangle<double>? _viewBox(XmlElement node) {
    final numbers = [
      for (final word in (_attribute(node, 'viewBox', _svg) ?? '').split(
        RegExp(r'[\s,]+'),
      ))
        ?double.tryParse(word),
    ];
    return switch (numbers) {
      [final x, final y, final w, final h] => math.Rectangle(x, y, w, h),
      _ => null,
    };
  }

  static ({
    double left,
    double top,
    double right,
    double bottom,
    (double, double) first,
  })
  _bounds(List<ShapeOutlinePart> parts) {
    var (left, top) = (double.infinity, double.infinity);
    var (right, bottom) = (-double.infinity, -double.infinity);
    (double, double)? first;
    for (final (_, points) in parts.expand((part) => part.steps)) {
      for (var i = 0; i + 1 < points.length; i += 2) {
        final (x, y) = (points[i], points[i + 1]);
        first ??= (x, y);
        (left, top) = (math.min(left, x), math.min(top, y));
        (right, bottom) = (math.max(right, x), math.max(bottom, y));
      }
    }
    return (
      left: left,
      top: top,
      right: right,
      bottom: bottom,
      first: first ?? (0, 0),
    );
  }

  static ShapeOutline _moved(
    List<ShapeOutlinePart> parts,
    double left,
    double top,
    double width,
    double height,
  ) => (
    width: width,
    height: height,
    parts: [
      for (final part in parts)
        (
          filled: part.filled,
          drawn: part.drawn,
          steps: [
            for (final (step, points) in part.steps)
              (
                step,
                [
                  for (final (index, value) in points.indexed)
                    value - (index.isEven ? left : top),
                ],
              ),
          ],
        ),
    ],
  );

  ShapeOutline? _enhanced(
    XmlElement geometry,
    List<double> modifiers,
    double width,
    double height, {
    required bool stroked,
    required bool filled,
  }) {
    // Newer steps have an attribute of their own.
    final path = [
      for (final attribute in geometry.attributes)
        if (attribute.localName == 'enhanced-path') attribute,
    ]..sort((a, b) => a.namespaceUri == draw ? 1 : -1);
    if (path.isEmpty || width <= 0 || height <= 0) return null;
    var box = _viewBox(geometry);
    if (box == null || box.width <= 0 || box.height <= 0) {
      box = math.Rectangle(0, 0, width * 2540 / 96, height * 2540 / 96);
    }
    final numbers = OdsShapeNumbers(
      box: box,
      modifiers: modifiers,
      formulas: {
        for (final equation in geometry.childrenNamed(
          'equation',
          namespaceUri: draw,
        ))
          _attribute(equation, 'name', draw) ?? '':
              _attribute(equation, 'formula', draw) ?? '',
      },
      width: width,
      height: height,
      stroked: stroked,
      filled: filled,
    );
    final parts = OdsShapePath.enhanced(path.first.value, numbers.value);
    return parts == null
        ? null
        : _moved(parts, box.left, box.top, box.width, box.height);
  }

  /// The angle in radians against the clock, and how far it is moved after it.
  static ({double angle, (double, double) move}) _transform(String text) {
    var angle = 0.0;
    var move = (0.0, 0.0);
    for (final step in RegExp(r'([a-zA-Z]+)\s*\(([^)]*)\)').allMatches(text)) {
      final words = step[2]!.trim().split(RegExp(r'[\s,]+'));
      switch (step[1]) {
        case 'rotate':
          final by = double.tryParse(words.first) ?? 0;
          final (sin, cos) = (math.sin(by), math.cos(by));
          angle += by;
          move = (
            move.$1 * cos + move.$2 * sin,
            -move.$1 * sin + move.$2 * cos,
          );
        case 'translate':
          move = (
            move.$1 + (length(words.first) ?? 0),
            move.$2 + (length(words.elementAtOrNull(1)) ?? 0),
          );
      }
    }
    return (angle: angle, move: move);
  }

  // Kinds.

  static const _plain = {'rectangle': 'rect', 'ellipse': 'ellipse'};

  /// Those that come without an outline of their own.
  static const _old = {
    'round-rectangle': 'roundRect',
    'isosceles-triangle': 'triangle',
    'right-triangle': 'rtTriangle',
    'diamond': 'diamond',
    'parallelogram': 'parallelogram',
    'trapezoid': 'trapezoid',
    'hexagon': 'hexagon',
    'octagon': 'octagon',
    'cross': 'plus',
    'star5': 'star5',
    'star8': 'star8',
    'right-arrow': 'rightArrow',
    'left-arrow': 'leftArrow',
    'up-arrow': 'upArrow',
    'down-arrow': 'downArrow',
    'left-right-arrow': 'leftRightArrow',
    'up-down-arrow': 'upDownArrow',
    'heart': 'heart',
    'smiley': 'smileyFace',
    'can': 'can',
    'cube': 'cube',
    'ring': 'donut',
    'moon': 'moon',
    'sun': 'sun',
    'chevron': 'chevron',
    'pentagon-right': 'homePlate',
    'rectangular-callout': 'wedgeRectCallout',
    'round-rectangular-callout': 'wedgeRoundRectCallout',
    'round-callout': 'wedgeEllipseCallout',
    'cloud-callout': 'cloudCallout',
    'left-brace': 'leftBrace',
    'right-brace': 'rightBrace',
    'left-bracket': 'leftBracket',
    'right-bracket': 'rightBracket',
  };

  /// The kind in newer files, for a shape that comes from one of them.
  static String? _newPreset(String type) {
    if (!type.startsWith('ooxml-')) return null;
    final name = type.substring(6);
    return PresetPaths.of(name, 1, 1) == null ? null : name;
  }

  static Map<String, int> _guides(String name, List<double> modifiers) {
    final names = switch (name) {
      'star5' || 'star7' || 'pentagon' => ['adj', 'hf', 'vf'],
      'star6' || 'star10' => ['adj', 'hf'],
      'hexagon' => ['adj', 'vf'],
      _ when modifiers.length == 1 && !name.contains('Connector') => ['adj'],
      _ => [for (var i = 1; i <= modifiers.length; i++) 'adj$i'],
    };
    return {
      for (final (index, name)
          in (name == 'pentagon' ? names.skip(1) : names).indexed)
        if (modifiers.elementAtOrNull(index) case final value?
            when value.abs() < 1e9)
          name: value.round(),
    };
  }

  // Colors and lines.

  static String? _hex(String? color) =>
      color != null && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(color)
      ? color.substring(1).toUpperCase()
      : null;

  static double? _share(String? text) {
    final value = double.tryParse((text ?? '').replaceAll('%', '').trim());
    return value == null ? null : (value / 100).clamp(0.0, 1.0);
  }

  void _writeFill(DrawingElement a, _Look look, bool filled) {
    final kind = look.of('graphic', 'fill');
    if (!filled || kind == 'hatch' || kind == 'bitmap') {
      a('noFill');
      return;
    }
    final opacity = _share(look.of('graphic', 'opacity')) ?? 1;
    void paint(String color) => a('srgbClr', {'val': color}, () {
      if (opacity < 1) a('alpha', {'val': '${(opacity * 100000).round()}'});
    });
    final gradient = kind == 'gradient'
        ? _definitions['gradient:${look.of('graphic', 'fill-gradient-name')}']
        : null;
    if (gradient != null) {
      final from = _hex(_attribute(gradient, 'start-color', draw)) ?? 'FFFFFF';
      final to = _hex(_attribute(gradient, 'end-color', draw)) ?? 'FFFFFF';
      final style = _attribute(gradient, 'style', draw) ?? 'linear';
      final border =
          ((_share(_attribute(gradient, 'border', draw)) ?? 0) * 100000)
              .round();
      // That of others is before the first color.
      final edge = style == 'axial' ? 0 : border;
      final round = style != 'linear' && style != 'axial';
      // Newer files can have more than two colors.
      final several = [
        for (final stop in gradient.childrenNamed('gradient-stop'))
          (
            (((double.tryParse(stop.getAttribute('offset') ?? '') ?? 0) *
                        (100000 - edge)) +
                    edge)
                .round()
                .clamp(0, 100000),
            _hex(stop.getAttribute('color-value')) ?? from,
          ),
      ];
      final colors = several.length > 1
          ? several
          : [(edge, from), (100000, to)];
      final stops = switch (style) {
        'linear' => colors,
        // From the middle to both edges.
        'axial' => [
          for (final (at, color) in colors.reversed)
            (50000 - at * (100000 - border) ~/ 200000, color),
          for (final (at, color) in colors)
            if (at > 0) (50000 + at * (100000 - border) ~/ 200000, color),
        ],
        // From the middle to the edge.
        _ => [for (final (at, color) in colors.reversed) (100000 - at, color)],
      };
      a('gradFill', {'rotWithShape': '1'}, () {
        a('gsLst', null, () {
          for (final (place, color) in stops) {
            a('gs', {'pos': '$place'}, () => paint(color));
          }
        });
        if (round) {
          a('path', {'path': 'circle'}, () {
            a('fillToRect', {
              for (final side in ['l', 't', 'r', 'b']) side: '50000',
            });
          });
        } else {
          final text = _attribute(gradient, 'angle', draw) ?? '0';
          // Old files have tenths of a degree.
          final angle = text.endsWith('deg')
              ? double.tryParse(text.substring(0, text.length - 3)) ?? 0
              : (double.tryParse(text) ?? 0) / 10;
          a('lin', {
            'ang': '${((90 - angle) % 360 * 60000).round()}',
            'scaled': '0',
          });
        }
      });
      return;
    }
    a(
      'solidFill',
      null,
      () => paint(_hex(look.of('graphic', 'fill-color')) ?? '729FCF'),
    );
  }

  void _writeLine(
    DrawingElement a,
    _Look look,
    bool stroked, {
    required bool ends,
  }) {
    final width = length(look.of('graphic', 'stroke-width')) ?? 0;
    // The thinnest line has no width at all.
    final points = math.max(width * .75, .25);
    a('ln', {'w': '${(points * 12700).round().clamp(0, 20116800)}'}, () {
      if (!stroked) {
        a('noFill');
        return;
      }
      final opacity = _share(look.of('graphic', 'stroke-opacity')) ?? 1;
      a('solidFill', null, () {
        final color = _hex(look.of('graphic', 'stroke-color')) ?? '3465A4';
        a('srgbClr', {'val': color}, () {
          if (opacity < 1) a('alpha', {'val': '${(opacity * 100000).round()}'});
        });
      });
      if (look.of('graphic', 'stroke') == 'dash') {
        final dash =
            _definitions['stroke-dash:${look.of('graphic', 'stroke-dash')}'];
        final lengths = dash == null
            ? DrawingLineStyle.dashesOf('dash')
            : _dashes(dash, math.max(width, 1));
        final name = DrawingLineStyle.nameOfDashes(lengths);
        if (name != null) {
          a('prstDash', {'val': name});
        } else {
          a('custDash', null, () {
            for (var i = 0; i < lengths.length; i += 2) {
              a('ds', {
                'd': '${(lengths[i] * 100000).round()}',
                'sp': '${(lengths[i + 1] * 100000).round()}',
              });
            }
          });
        }
      }
      if (!ends) return;
      for (final (name, property) in const [
        ('headEnd', 'marker-start'),
        ('tailEnd', 'marker-end'),
      ]) {
        final marker = (look.of('graphic', property) ?? '').toLowerCase();
        if (marker.isEmpty) continue;
        a(name, {
          'type': switch (marker) {
            _ when marker.contains('oval') || marker.contains('circle') =>
              'oval',
            _ when marker.contains('diamond') || marker.contains('square') =>
              'diamond',
            _ when marker.contains('stealth') || marker.contains('concave') =>
              'stealth',
            _ when marker.contains('open') => 'arrow',
            _ => 'triangle',
          },
        });
      }
    });
  }

  /// Dashes and spaces after each other, as multiples of the [width].
  static List<double> _dashes(XmlElement dash, double width) {
    double? long(String name) {
      final text = _attribute(dash, name, draw);
      if (text == null) return null;
      final own = text.trim().endsWith('%')
          ? (double.tryParse(text.replaceAll('%', '').trim()) ?? 0) / 100
          : (length(text) ?? 0) / width;
      return own.isFinite ? own.clamp(0.0, 1000.0) : null;
    }

    int count(String name) =>
        (int.tryParse(_attribute(dash, name, draw) ?? '') ?? 0).clamp(0, 16);
    final space = long('distance') ?? 1;
    // Dots are as long as they are wide.
    double or1(double? length) => length == null || length == 0 ? 1 : length;
    final lengths = [
      for (final name in ['dots1', 'dots2'])
        for (var i = 0; i < count(name); i++) ...[
          or1(long('$name-length')),
          space,
        ],
    ];
    return lengths.isEmpty ? [1, space] : lengths;
  }

  // Text.

  Map<String, String> _body(
    _Look look, {
    required bool box,
    required bool custom,
  }) {
    final all = length(look.of('graphic', 'padding'));
    return {
      'wrap':
          custom && look.of('graphic', 'wrap-option') == 'no-wrap' ||
              box && look.of('graphic', 'auto-grow-width') == 'true'
          ? 'none'
          : 'square',
      for (final (name, side) in const [
        ('lIns', 'left'),
        ('tIns', 'top'),
        ('rIns', 'right'),
        ('bIns', 'bottom'),
      ])
        name:
            '${DrawingmlVisualIo.pixelsToEmu(length(look.of('graphic', 'padding-$side')) ?? all ?? 0)}',
      'anchor': switch (look.of('graphic', 'textarea-vertical-align')) {
        'middle' || 'justify' => 'ctr',
        'bottom' => 'b',
        _ => 't',
      },
    };
  }

  List<XmlElement> _chain(String family, String? name) {
    final chain = <XmlElement>[];
    var next = name;
    while (next != null && chain.length < 20) {
      final style = _styles['$family:$next'];
      if (style == null || chain.contains(style)) break;
      chain.add(style);
      next = style.getAttribute('parent-style-name');
    }
    final otherwise = _styles['$family:'];
    if (family == 'graphic' && otherwise != null) chain.add(otherwise);
    return chain;
  }

  List<ShapeParagraph> _paragraphs(
    XmlElement parent,
    _Look shape,
    String? textStyle, {
    required bool centered,
  }) {
    final around = _chain('paragraph', textStyle);
    final result = <ShapeParagraph>[];
    void visit(XmlElement parent, int depth) {
      for (final node in parent.childElements) {
        if (node.namespaceUri != _text || depth > 16) continue;
        if (node.localName != 'p' && node.localName != 'h') {
          visit(node, depth + 1);
          continue;
        }
        if (result.length >= 1000 || _letters > 1000000) return;
        final chain = [
          ..._chain('paragraph', _attribute(node, 'style-name', _text)),
          ...around,
          ...shape.styles,
        ];
        final look = _Look(chain);
        final parts = <SmlRichStringPart>[];
        _spans(node, chain, parts, 0);
        final rtl =
            look
                .of('paragraph', 'writing-mode', but: 'page')
                ?.startsWith('rl') ??
            false;
        // LibreOffice has the start of a line on the left in shapes, also from
        // right to left.
        final align = switch (look.of('paragraph', 'text-align')) {
          'center' => 'ctr',
          'justify' => 'just',
          'right' || 'end' => 'r',
          _ => 'l',
        };
        result.add((
          align: centered && align == 'l' ? 'ctr' : align,
          rightToLeft: rtl,
          parts: parts,
        ));
      }
    }

    visit(parent, 0);
    return result;
  }

  void _spans(
    XmlElement parent,
    List<XmlElement> chain,
    List<SmlRichStringPart> parts,
    int depth,
  ) {
    void add(String text) {
      if (text.isEmpty) return;
      _letters += text.length;
      parts.add((text: text, font: _font(_Look(chain))));
    }

    for (final node in parent.children) {
      if (node is! XmlElement) {
        if (node is XmlText) add(node.text.replaceAll(RegExp(r'\s+'), ' '));
        if (node is XmlCdata) add(node.text.replaceAll(RegExp(r'\s+'), ' '));
        continue;
      }
      if (node.namespaceUri != _text || depth > 32) continue;
      switch (node.localName) {
        case 's':
          final count = int.tryParse(_attribute(node, 'c', _text) ?? '') ?? 1;
          add(' ' * count.clamp(1, 1000));
        case 'tab':
          add('\t');
        case 'line-break':
          add('\n');
        case 'span':
          _spans(
            node,
            [
              ..._chain('text', _attribute(node, 'style-name', _text)),
              ...chain,
            ],
            parts,
            depth + 1,
          );
        case 'a' || 'date' || 'time' || 'sheet-name' || 'page-number':
          _spans(node, chain, parts, depth + 1);
      }
    }
  }

  ({
    String family,
    double size,
    bool bold,
    bool italic,
    bool strike,
    String underline,
    String rgb,
    SmlRunVerticalPosition position,
  })
  _font(_Look look) {
    String? text(String name) => look.of('text', name);
    final weight = text('font-weight') ?? 'normal';
    final underline = text('text-underline-style') ?? 'none';
    final strike = text('text-line-through-style') ?? 'none';
    // The name of a font face, or the family itself.
    final own = text('font-family')?.split(',').first.trim();
    return (
      family:
          _fonts[text('font-name')] ??
          own?.replaceAll(RegExp(r'''^["']|["']$'''), '') ??
          '',
      size: (length(text('font-size')) ?? 16) * .75,
      bold: weight == 'bold' || (int.tryParse(weight) ?? 0) >= 600,
      italic: const {'italic', 'oblique'}.contains(text('font-style')),
      strike: strike != 'none',
      underline: underline == 'none'
          ? ''
          : text('text-underline-type') == 'double'
          ? 'double'
          : 'single',
      rgb: look.color,
      position: SmlRunVerticalPosition.baseline,
    );
  }
}

/// What styles say, of which the first ones count.
class _Look {
  const _Look(this.styles);

  final List<XmlElement> styles;

  /// That of letters, which are black without one or with that of the program.
  String get color {
    for (final style in styles) {
      for (final group in style.childrenNamed('text-properties')) {
        if (group.getAttribute('use-window-font-color') == 'true') {
          return '000000';
        }
        final own = OdsShapes._hex(group.getAttribute('color'));
        if (own != null) return own;
      }
    }
    return '000000';
  }

  String? of(String kind, String name, {String? but}) {
    for (final style in styles) {
      for (final group in style.childrenNamed('$kind-properties')) {
        if (group.getAttribute(name) case final value? when value != but) {
          return value;
        }
      }
    }
    return null;
  }
}
