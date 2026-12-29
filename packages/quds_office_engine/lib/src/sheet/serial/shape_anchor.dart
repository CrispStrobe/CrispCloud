import 'dart:math' as math;

import '../../visual/drawingml_visual_io.dart';
import '../../visual/office_visual.dart';
import '../../xml/namespaces.dart';
import '../../xml/xml_writer.dart';
import '../shared_strings.dart';

/// Writes an element of DrawingML.
typedef DrawingElement =
    void Function(
      String name, [
      Map<String, String>? attributes,
      void Function()? body,
    ]);

/// Outlines with their steps, which are `M`, `L`, `C` or `Z`.
typedef ShapeOutline = ({
  double width,
  double height,
  List<ShapeOutlinePart> parts,
});

/// One of them, and whether it is an area and a line.
typedef ShapeOutlinePart = ({
  bool filled,
  bool drawn,
  List<(String, List<double>)> steps,
});

/// A paragraph, with its side in the words of DrawingML.
typedef ShapeParagraph = ({
  String align,
  bool rightToLeft,
  List<SmlRichStringPart> parts,
});

/// Says in the words of newer files what a shape on a sheet looks like that
/// comes from a file of another kind.
abstract final class ShapeAnchor {
  /// The names that the anchors need.
  static const namespaces = {
    'xdr': OfficeNamespaces.xdr,
    'a': OfficeNamespaces.a,
  };

  /// An anchor from [start] to [end], for a place of [width] and [height]
  /// pixels. [look] writes the outline, the colors and the line for the size
  /// that it is told.
  static String write({
    required int id,
    required String name,
    required SmlDrawingMarker start,
    required SmlDrawingMarker end,
    required double width,
    required double height,
    required void Function(DrawingElement a, double width, double height) look,
    String description = '',
    String? moves,
    bool prints = true,
    bool textBox = false,
    bool connector = false,
    double degrees = 0,
    bool flipH = false,
    bool flipV = false,
    Map<String, String> body = const {},
    List<ShapeParagraph> text = const [],
  }) {
    final w = XmlWriter();
    void element(String name, void Function() body, [Map<String, String>? of]) {
      w.writeStartElement(name, prefix: 'xdr');
      of?.forEach(w.writeAttribute);
      body();
      w.writeEndElement();
    }

    void a(String name, [Map<String, String>? of, void Function()? body]) {
      w.writeStartElement(name, prefix: 'a');
      of?.forEach(w.writeAttribute);
      body?.call();
      w.writeEndElement();
    }

    void marker(String name, SmlDrawingMarker marker) => element(name, () {
      for (final (name, value) in [
        ('col', marker.col),
        ('colOff', marker.colEmu),
        ('row', marker.row),
        ('rowOff', marker.rowEmu),
      ]) {
        element(name, () => w.writeText('$value'));
      }
    });

    w.writeStartElement('twoCellAnchor', prefix: 'xdr');
    if (moves != null) w.writeAttribute('editAs', moves);
    marker('from', start);
    marker('to', end);
    element(connector ? 'cxnSp' : 'sp', () {
      element(connector ? 'nvCxnSpPr' : 'nvSpPr', () {
        element('cNvPr', () {}, {
          'id': '$id',
          'name': name.isEmpty ? 'Shape $id' : name,
          if (description.isNotEmpty) 'descr': description,
        });
        element(connector ? 'cNvCxnSpPr' : 'cNvSpPr', () {}, {
          if (textBox) 'txBox': '1',
        });
      });
      element('spPr', () {
        // Such a shape has the cells that it covers when it is turned.
        final quarter = degrees % 180 >= 45 && degrees % 180 < 135;
        final (cx, cy) = quarter ? (height, width) : (width, height);
        a(
          'xfrm',
          {
            if (degrees != 0) 'rot': '${(degrees % 360 * 60000).round()}',
            if (flipH) 'flipH': '1',
            if (flipV) 'flipV': '1',
          },
          () {
            a('off', {'x': '0', 'y': '0'});
            a('ext', {
              'cx': '${DrawingmlVisualIo.pixelsToEmu(cx)}',
              'cy': '${DrawingmlVisualIo.pixelsToEmu(cy)}',
            });
          },
        );
        look(a, cx, cy);
      });
      if (text.isNotEmpty && !connector) {
        element('txBody', () {
          a('bodyPr', {
            // In newer files the text would be turned over, too.
            if (flipV) 'rot': '10800000',
            ...body,
          });
          a('lstStyle');
          for (final paragraph in text) {
            a('p', null, () => _paragraph(w, a, paragraph));
          }
        });
      }
    }, connector ? {'macro': ''} : {'macro': '', 'textlink': ''});
    element('clientData', () {}, {if (!prints) 'fPrintsWithSheet': '0'});
    w.writeEndElement();
    return w.toXml();
  }

  static void _paragraph(
    XmlWriter w,
    DrawingElement a,
    ShapeParagraph paragraph,
  ) {
    a('pPr', {'algn': paragraph.align, if (paragraph.rightToLeft) 'rtl': '1'});
    for (final part in paragraph.parts) {
      a('r', null, () {
        final font = part.font;
        a(
          'rPr',
          {
            if (font != null && font.size > 0)
              'sz': '${(font.size * 100).round()}',
            if (font?.bold ?? false) 'b': '1',
            if (font?.italic ?? false) 'i': '1',
            if (font?.underline case final kind? when kind.isNotEmpty)
              'u': kind.startsWith('double') ? 'dbl' : 'sng',
            if (font?.strike ?? false) 'strike': 'sngStrike',
          },
          () {
            if (font == null) return;
            if (font.rgb.length == 6) {
              a('solidFill', null, () => a('srgbClr', {'val': font.rgb}));
            }
            if (font.family.isNotEmpty) {
              a('latin', {'typeface': font.family});
              a('cs', {'typeface': font.family});
            }
          },
        );
        a('t', null, () => w.writeText(part.text));
      });
    }
  }

  /// A kind of shape with a name, and how large its corners and tips are.
  static void preset(
    DrawingElement a,
    String name, [
    Map<String, int> guides = const {},
  ]) => a('prstGeom', {'prst': name}, () {
    a('avLst', null, () {
      guides.forEach(
        (name, value) => a('gd', {'name': name, 'fmla': 'val $value'}),
      );
    });
  });

  /// An outline that a file draws itself.
  static void outline(DrawingElement a, ShapeOutline outline) {
    a('custGeom', null, () {
      for (final name in ['avLst', 'gdLst', 'ahLst', 'cxnLst']) {
        a(name);
      }
      a('rect', {'l': '0', 't': '0', 'r': 'r', 'b': 'b'});
      a('pathLst', null, () {
        for (final part in outline.parts) {
          a(
            'path',
            {
              'w': '${outline.width.round()}',
              'h': '${outline.height.round()}',
              if (!part.filled) 'fill': 'none',
              if (!part.drawn) 'stroke': '0',
            },
            () {
              for (final (step, points) in part.steps) {
                final name = switch (step) {
                  'M' => 'moveTo',
                  'L' => 'lnTo',
                  'C' => 'cubicBezTo',
                  _ => 'close',
                };
                a(name, null, () {
                  for (var i = 0; i + 1 < points.length; i += 2) {
                    a('pt', {
                      'x': '${points[i].round()}',
                      'y': '${points[i + 1].round()}',
                    });
                  }
                });
              }
            },
          );
        }
      });
    });
  }
}

/// Draws the parts of an outline, in one unit after the other.
class ShapePen {
  final parts = <ShapeOutlinePart>[];
  var _steps = <(String, List<double>)>[];
  var _filled = true;
  var _drawn = true;

  /// Where the last step ended, if there was one.
  (double, double)? at;

  bool get isEmpty => parts.isEmpty && _steps.isEmpty;

  void _add(String step, List<(double, double)> points) {
    if (points.isNotEmpty) at = points.last;
    _steps.add((
      step,
      [
        for (final (x, y) in points) ...[x, y],
      ],
    ));
  }

  void move((double, double) to) => _add('M', [to]);

  void line((double, double) to) => _add(at == null ? 'M' : 'L', [to]);

  void curve(
    (double, double) first,
    (double, double) second,
    (double, double) to,
  ) {
    if (at == null) move(first);
    _add('C', [first, second, to]);
  }

  void close() => _add('Z', const []);

  /// What is drawn next is no area, or has no line.
  void leaveOut({bool area = false, bool line = false}) {
    if (area) _filled = false;
    if (line) _drawn = false;
  }

  /// Ends one outline, so that others can look another way.
  void end() {
    if (_steps.any((step) => step.$1 == 'L' || step.$1 == 'C')) {
      parts.add((filled: _filled, drawn: _drawn, steps: _steps));
    }
    _steps = [];
    _filled = true;
    _drawn = true;
    at = null;
  }

  /// Part of an ellipse, in radians clockwise, [joined] to what is there.
  void arc(
    (double, double) center,
    double rx,
    double ry,
    double from,
    double sweep, {
    required bool joined,
  }) {
    (double, double) on(double angle) =>
        (center.$1 + rx * math.cos(angle), center.$2 + ry * math.sin(angle));
    if (joined) {
      line(on(from));
    } else {
      move(on(from));
    }
    if (!sweep.isFinite || sweep == 0) return;
    final turn = sweep.clamp(-2 * math.pi, 2 * math.pi);
    final count = (turn.abs() / (math.pi / 2) - 1e-9).ceil();
    final part = turn / count;
    final k = 4 / 3 * math.tan(part / 4);
    for (var i = 0; i < count; i++) {
      final (a, b) = (from + part * i, from + part * (i + 1));
      final (start, end) = (on(a), on(b));
      curve(
        (start.$1 - rx * k * math.sin(a), start.$2 + ry * k * math.cos(a)),
        (end.$1 + rx * k * math.sin(b), end.$2 - ry * k * math.cos(b)),
        end,
      );
    }
  }

  /// Part of the ellipse in a box, from the direction of one point to that of
  /// another, [clockwise] or the other way.
  void arcBetween(
    (double, double) first,
    (double, double) last,
    (double, double) start,
    (double, double) end, {
    required bool clockwise,
    required bool joined,
  }) {
    final center = ((first.$1 + last.$1) / 2, (first.$2 + last.$2) / 2);
    final rx = (last.$1 - first.$1).abs() / 2;
    final ry = (last.$2 - first.$2).abs() / 2;
    double direction((double, double) point) => math.atan2(
      (point.$2 - center.$2) / (ry == 0 ? 1 : ry),
      (point.$1 - center.$1) / (rx == 0 ? 1 : rx),
    );
    final from = direction(start);
    var sweep = (direction(end) - from) % (2 * math.pi);
    if (sweep == 0) sweep = 2 * math.pi;
    if (!clockwise) sweep -= 2 * math.pi;
    if (sweep == 0) sweep = -2 * math.pi;
    arc(center, rx, ry, from, sweep, joined: joined);
  }

  /// A quarter of an ellipse that begins along one axis, [flat] or upright.
  void quarter((double, double) to, {required bool flat}) {
    final start = at ?? to;
    const k = 0.5522847498;
    final (dx, dy) = (to.$1 - start.$1, to.$2 - start.$2);
    curve(
      flat ? (start.$1 + dx * k, start.$2) : (start.$1, start.$2 + dy * k),
      flat ? (to.$1, to.$2 - dy * k) : (to.$1 - dx * k, to.$2),
      to,
    );
  }

  /// A curve with one point that pulls at it.
  void pull((double, double) by, (double, double) to) {
    final start = at ?? by;
    double part(double a, double b) => a + (b - a) * 2 / 3;
    curve(
      (part(start.$1, by.$1), part(start.$2, by.$2)),
      (part(to.$1, by.$1), part(to.$2, by.$2)),
      to,
    );
  }
}
