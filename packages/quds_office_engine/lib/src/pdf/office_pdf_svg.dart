import 'dart:convert';
import 'dart:typed_data';

import '../xml/xml_node.dart';
import '../xml/xml_reader.dart';
import 'pdf_canvas.dart';

const _svgNamespace = 'http://www.w3.org/2000/svg';
const _numberPattern = r'[-+]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][-+]?\d+)?';
final _number = RegExp('^$_numberPattern\$');
final _token = RegExp('$_numberPattern|[A-Za-z]');
final _separator = RegExp(r'^[\s,]*$');
final _hexColor = RegExp(r'^#[a-fA-F0-9]{6}$');
final _localPaint = RegExp(r'^url\(#([A-Za-z_][\w.-]*)\)$');
const _matrixSeparator = r'(?:\s*,\s*|\s+)';
final _translationMatrix = RegExp(
  r'^matrix\(\s*1'
  '${_matrixSeparator}0${_matrixSeparator}0${_matrixSeparator}1'
  '$_matrixSeparator($_numberPattern)$_matrixSeparator($_numberPattern)'
  r'\s*\)$',
);

typedef _Bounds = ({double x, double y, double w, double h});
typedef _PathStep = ({String command, List<double> args});

/// Bounded, self-contained SVG artwork that can be emitted as PDF vectors.
/// A picture keeps its compatibility preview when the artwork uses other features.
final class OfficePdfSvg {
  OfficePdfSvg._(this._bounds, this._marks);

  final _Bounds _bounds;
  final List<_SvgMark> _marks;

  /// Recognizes an SVG whose entire visible content this renderer can paint.
  static OfficePdfSvg? tryParse(
    Uint8List bytes, {
    bool generatedMetafile = false,
  }) {
    if (bytes.isEmpty || bytes.length > 256 * 1024) return null;
    try {
      final text = utf8.decode(bytes);
      if (text.contains('<!DOCTYPE') || text.contains('<!ENTITY')) return null;
      final root = XmlDocument.parse(text).root;
      if (root == null || root.localName != 'svg') return null;
      _attributes(root, const {
        'viewBox',
        'version',
        'overflow',
        'width',
        'height',
      });
      if (root.getAttribute('overflow') case final String overflow
          when overflow != 'hidden') {
        throw const FormatException('Unsupported SVG overflow');
      }
      final values = (root.getAttribute('viewBox') ?? '').trim().split(
        RegExp(r'[\s,]+'),
      );
      if (values.length != 4) return null;
      final bounds = (
        x: _value(values[0]),
        y: _value(values[1]),
        w: _value(values[2]),
        h: _value(values[3]),
      );
      if (bounds.w < 1e-6 || bounds.h < 1e-6) return null;
      final width = root.getAttribute('width');
      final height = root.getAttribute('height');
      // These explicit dimensions preserve the viewBox aspect and mapping.
      if ((width != null || height != null) &&
          (width == null ||
              height == null ||
              _value(width) != bounds.w ||
              _value(height) != bounds.h)) {
        return null;
      }
      final children = root.childElements.toList();
      final gradients = <String, PdfAxialGradient>{};
      for (final defs in children.where((e) => e.localName == 'defs')) {
        _attributes(defs, const {});
        for (final child in defs.childElements) {
          if (child.localName != 'linearGradient' || gradients.length >= 16) {
            throw const FormatException('Unsupported SVG definition');
          }
          _attributes(child, const {
            'id',
            'gradientUnits',
            'x1',
            'x2',
            'y1',
            'y2',
          });
          final id = child.getAttribute('id');
          if (id == null ||
              gradients.containsKey(id) ||
              child.getAttribute('gradientUnits') != 'userSpaceOnUse') {
            throw const FormatException('Unsupported SVG gradient');
          }
          final stops = <({double offset, int rgb})>[];
          for (final stop in child.childElements) {
            _attributes(stop, const {'offset', 'stop-color'});
            if (stop.localName != 'stop' ||
                stop.childElements.isNotEmpty ||
                stops.length >= 32) {
              throw const FormatException('Unsupported SVG gradient stop');
            }
            final offset = _attribute(stop, 'offset');
            if (offset < 0 ||
                offset > 1 ||
                stops.isNotEmpty && offset <= stops.last.offset) {
              throw const FormatException('Invalid SVG gradient offset');
            }
            stops.add((
              offset: offset,
              rgb: _color(stop.getAttribute('stop-color')),
            ));
          }
          if (stops.length < 2 ||
              stops.first.offset != 0 ||
              stops.last.offset != 1) {
            throw const FormatException('Unsupported SVG gradient stops');
          }
          final x1 = _attribute(child, 'x1');
          final y1 = _attribute(child, 'y1');
          final x2 = _attribute(child, 'x2');
          final y2 = _attribute(child, 'y2');
          if (x1 == x2 && y1 == y2) {
            throw const FormatException('Degenerate SVG gradient');
          }
          gradients[id] = (x1: x1, y1: y1, x2: x2, y2: y2, stops: stops);
        }
      }
      final marks = <_SvgMark>[];
      for (final element in children) {
        if (element.localName == 'defs') continue;
        if (element.localName == 'g') {
          _attributes(element, const {'opacity'});
          final opacity = _attribute(element, 'opacity');
          if (opacity < 0 || opacity > 1) {
            throw const FormatException('Invalid SVG group opacity');
          }
          final rects = <_Bounds>[];
          for (final child in element.childElements) {
            if (child.localName != 'rect' || rects.length >= 64) {
              throw const FormatException('Unsupported SVG group');
            }
            final mark = _shape(child, gradients, opacity);
            final rect = mark.rect!;
            if (rects.any(
              (r) =>
                  rect.x < r.x + r.w &&
                  r.x < rect.x + rect.w &&
                  rect.y < r.y + r.h &&
                  r.y < rect.y + rect.h,
            )) {
              throw const FormatException('Overlapping SVG opacity group');
            }
            rects.add(rect);
            marks.add(mark);
          }
        } else {
          marks.add(
            _shape(element, gradients, 1, generatedMetafile: generatedMetafile),
          );
        }
        if (marks.length > 512) {
          throw const FormatException('Too many SVG shapes');
        }
      }
      return marks.isEmpty ? null : OfficePdfSvg._(bounds, marks);
    } on FormatException {
      return null;
    } on XmlParseException {
      return null;
    }
  }

  /// Paints the SVG using its own viewBox coordinate system.
  void paint(
    PdfCanvas canvas,
    double x,
    double y,
    double width,
    double height,
  ) {
    final sx = width / _bounds.w;
    final sy = height / _bounds.h;
    canvas.save();
    canvas.clipRect(x, y, width, height);
    canvas.translate(x - _bounds.x * sx, y - _bounds.y * sy);
    canvas.scaleAround(0, 0, sx, sy, precision: 8);
    for (final mark in _marks) {
      final saved =
          mark.opacity < 1 ||
          mark.gradient != null ||
          mark.metafile != null ||
          mark.translation != null;
      if (saved) canvas.save();
      if (mark.opacity < 1) canvas.setAlpha(mark.opacity);
      final metafile = mark.metafile;
      if (metafile != null) canvas.translate(metafile.x, metafile.y);
      if (mark.translation case final offset?) {
        canvas.translate(offset.x, offset.y);
      }
      if (mark.rect case final rect?) {
        canvas.rect(rect.x, rect.y, rect.w, rect.h);
      } else {
        for (final (:command, :args) in mark.path) {
          switch (command) {
            case 'M':
              canvas.moveTo(args[0], args[1]);
            case 'L':
              canvas.lineTo(args[0], args[1]);
            case 'C':
              canvas.curveTo(
                args[0],
                args[1],
                args[2],
                args[3],
                args[4],
                args[5],
              );
            case 'Z':
              canvas.closePath();
          }
        }
      }
      if (mark.gradient case final gradient?) {
        canvas.clip();
        canvas.paintAxialGradient(gradient);
      } else {
        final color = mark.color;
        if (color != null) {
          canvas.setFillColor(color.toRadixString(16).padLeft(6, '0'));
        }
        final stroke = metafile?.stroke;
        if (stroke != null) {
          canvas
            ..setStrokeColor(stroke.toRadixString(16).padLeft(6, '0'))
            ..setLineWidth(metafile!.strokeWidth)
            ..setLineCap(1)
            ..setLineJoin(1)
            ..resetDash();
          if (color != null) {
            canvas.fillAndStroke(evenOdd: mark.evenOdd);
          } else {
            canvas.stroke();
          }
        } else if (color != null) {
          canvas.fill(evenOdd: mark.evenOdd);
        }
      }
      if (saved) canvas.restore();
    }
    canvas.restore();
  }

  static _SvgMark _shape(
    XmlElement e,
    Map<String, PdfAxialGradient> gradients,
    double opacity, {
    bool generatedMetafile = false,
  }) {
    if (e.childElements.isNotEmpty) {
      throw const FormatException('Nested SVG shape');
    }
    final fill = e.getAttribute('fill');
    final paint = fill == null ? null : _localPaint.firstMatch(fill);
    final gradient = paint == null ? null : gradients[paint.group(1)];
    final color = generatedMetafile && fill == 'none'
        ? null
        : gradient == null
        ? _color(fill ?? '#000000')
        : 0;
    final metafile = generatedMetafile ? _metafileShape(e) : null;
    final rule = e.getAttribute('fill-rule') ?? 'nonzero';
    if (rule != 'nonzero' && rule != 'evenodd') {
      throw const FormatException('Unsupported SVG fill rule');
    }
    if (color == null && metafile?.stroke == null) {
      throw const FormatException('Unpainted SVG shape');
    }
    switch (e.localName) {
      case 'rect':
        _attributes(e, {
          'x',
          'y',
          'width',
          'height',
          'fill',
          if (generatedMetafile) ..._metafileAttributes,
        });
        final rect = (
          x: _value(e.getAttribute('x') ?? '0'),
          y: _value(e.getAttribute('y') ?? '0'),
          w: _attribute(e, 'width'),
          h: _attribute(e, 'height'),
        );
        if (rect.w < 0 || rect.h < 0) {
          throw const FormatException('Invalid SVG rectangle');
        }
        return _SvgMark(
          color,
          opacity,
          rect: rect,
          gradient: gradient,
          metafile: metafile,
        );
      case 'path':
        _attributes(e, {
          'd',
          'fill',
          'fill-rule',
          'transform',
          if (generatedMetafile) ..._metafileAttributes,
        });
        if (gradient != null) {
          throw const FormatException('Unsupported SVG path fill');
        }
        return _SvgMark(
          color,
          opacity,
          path: _path(e.getAttribute('d') ?? ''),
          evenOdd: rule == 'evenodd',
          metafile: metafile,
          translation: generatedMetafile
              ? null
              : _readPathTranslation(e.getAttribute('transform')),
        );
      default:
        throw const FormatException('Unsupported SVG shape');
    }
  }

  static ({double x, double y})? _readPathTranslation(String? transform) {
    if (transform == null) return null;
    final matrix = _translationMatrix.firstMatch(transform);
    if (matrix == null) {
      throw const FormatException('Unsupported SVG path transform');
    }
    return (x: _value(matrix[1]!), y: _value(matrix[2]!));
  }

  static const _metafileAttributes = {
    'transform',
    'stroke',
    'stroke-width',
    'stroke-linecap',
    'stroke-linejoin',
    'vector-effect',
    'fill-rule',
  };

  static _MetafileShape _metafileShape(XmlElement e) {
    final matrix = RegExp(
      r'^matrix\(1 0 0 1 ([^ ]+) ([^ ]+)\)$',
    ).firstMatch(e.getAttribute('transform') ?? '');
    final vectorEffect = e.getAttribute('vector-effect');
    if (matrix == null ||
        e.getAttribute('stroke-linecap') != 'round' ||
        e.getAttribute('stroke-linejoin') != 'round' ||
        vectorEffect != null && vectorEffect != 'non-scaling-stroke') {
      throw const FormatException('Unsupported metafile SVG geometry');
    }
    final stroke = e.getAttribute('stroke');
    final width = _attribute(e, 'stroke-width');
    if (width <= 0) throw const FormatException('Invalid metafile pen width');
    return (
      x: _value(matrix[1]!),
      y: _value(matrix[2]!),
      stroke: stroke == 'none' ? null : _color(stroke),
      strokeWidth: vectorEffect == null ? width : 0,
    );
  }

  static List<_PathStep> _path(String text) {
    const arity = {'M': 2, 'L': 2, 'C': 6, 'Z': 0};
    final tokens = <String>[];
    var end = 0;
    for (final match in _token.allMatches(text)) {
      if (!_separator.hasMatch(text.substring(end, match.start))) {
        throw const FormatException('Invalid SVG path token');
      }
      tokens.add(match.group(0)!);
      end = match.end;
    }
    if (tokens.isEmpty ||
        tokens.first != 'M' ||
        !_separator.hasMatch(text.substring(end))) {
      throw const FormatException('Invalid SVG path');
    }
    final result = <_PathStep>[];
    String? command;
    var index = 0;
    while (index < tokens.length) {
      if (arity.containsKey(tokens[index])) command = tokens[index++];
      final count = arity[command];
      if (count == null || index + count > tokens.length) {
        throw const FormatException('Unsupported SVG path command');
      }
      final args = [for (var j = 0; j < count; j++) _value(tokens[index++])];
      result.add((command: command!, args: args));
      if (command == 'M') command = 'L';
      if (command == 'Z') command = null;
    }
    return result;
  }

  static void _attributes(XmlElement element, Set<String> names) {
    if (element.namespaceUri != _svgNamespace ||
        element.attributes.any(
          (a) =>
              a.prefix != 'xmlns' &&
              !(a.prefix.isEmpty && a.localName == 'xmlns') &&
              (a.prefix.isNotEmpty || !names.contains(a.localName)),
        )) {
      throw const FormatException('Unsupported SVG attribute or namespace');
    }
  }

  static double _attribute(XmlElement element, String name) =>
      _value(element.getAttribute(name) ?? '');

  static double _value(String text) {
    if (!_number.hasMatch(text)) {
      throw const FormatException('Invalid SVG number');
    }
    final value = double.parse(text);
    if (!value.isFinite || value.abs() > 1e6) {
      throw const FormatException('SVG coordinate out of range');
    }
    return value;
  }

  static int _color(String? value) {
    if (value == null || !_hexColor.hasMatch(value)) {
      throw const FormatException('Unsupported SVG color');
    }
    return int.parse(value.substring(1), radix: 16);
  }
}

final class _SvgMark {
  const _SvgMark(
    this.color,
    this.opacity, {
    this.rect,
    this.path = const [],
    this.evenOdd = false,
    this.gradient,
    this.metafile,
    this.translation,
  });

  final int? color;
  final double opacity;
  final _Bounds? rect;
  final List<_PathStep> path;
  final bool evenOdd;
  final PdfAxialGradient? gradient;
  final _MetafileShape? metafile;
  final ({double x, double y})? translation;
}

typedef _MetafileShape = ({
  double x,
  double y,
  int? stroke,
  double strokeWidth,
});
