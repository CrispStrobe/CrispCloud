import 'dart:math' as math;
import 'dart:typed_data';

import '../slide/model/pml_numbering.dart';
import '../slide/model/pml_presentation.dart';
import '../slide/shapes/preset_paths.dart';
import '../visual/drawing_line_style.dart';
import '../xml/xml_writer.dart';
import 'odf_text.dart';

/// Writes text boxes, arrows and other shapes into OpenDocument files.
class OdfShapeWriter {
  OdfShapeWriter({
    required this.font,
    required this.addMedia,
    this.fontSize = 11,
    this.stylePrefix = '',
  });

  /// The family and the size of letters that have none of their own.
  final String font;
  final double fontSize;

  /// What the names of the styles begin with.
  final String stylePrefix;

  /// Puts a picture into the file and tells its path.
  final String Function(Uint8List bytes) addMedia;

  final _styles = <String, String>{};
  final _definitions = <String, String>{};

  /// The styles of the shapes and their texts, for the part they are in.
  Iterable<String> get styles => [
    for (final MapEntry(key: look, value: name) in _styles.entries)
      look.replaceFirstMapped(
        RegExp('^<(style:style|text:list-style)'),
        (match) => '${match[0]} style:name="$name"',
      ),
  ];

  /// Gradients, dashes and arrows, for the common styles.
  Iterable<String> get definitions => _definitions.values;

  /// A length of pixels, of which an inch has 96.
  static String inches(double pixels) =>
      '${(pixels / 96).toStringAsFixed(4)}in';

  static String _points(double points) => inches(points * 96 / 72);

  /// The [shape] at a place in pixels. Its element has the [attributes].
  String write(
    PmlShape shape, {
    required double left,
    required double top,
    required double width,
    required double height,
    Map<String, String> attributes = const {},
    bool prints = true,
  }) {
    final (x, y) = (left, top);
    final PmlTransform(:flipH, :flipV) = shape.transform;
    final angle = -shape.transform.rotationDegrees * math.pi / 180;
    final turned = shape.transform.rot % 21600000 != 0;
    final (sin, cos) = (math.sin(angle), math.cos(angle));
    final (cx, cy) = (width / 2, height / 2);
    final w = XmlWriter();
    void start(String name, {bool size = true}) {
      w.writeStartElement(name, prefix: 'draw');
      attributes.forEach(w.writeAttribute);
      if (shape.name.isNotEmpty) w.writeAttribute('draw:name', shape.name);
      w.writeAttribute('draw:style-name', styleOf(shape, prints: prints));
      if (!size) return;
      w.writeAttribute('svg:width', inches(width));
      w.writeAttribute('svg:height', inches(height));
      if (turned) {
        w.writeAttribute(
          'draw:transform',
          'rotate (${angle.toStringAsFixed(6)}) translate '
              '(${inches(x + cx - cx * cos - cy * sin)} '
              '${inches(y + cy + cx * sin - cy * cos)})',
        );
      } else {
        w.writeAttribute('svg:x', inches(x));
        w.writeAttribute('svg:y', inches(y));
      }
    }

    if (shape.visual?.imageBytes case final bytes?) {
      start('frame');
      w.writeEmptyElement(
        'image',
        prefix: 'draw',
        attributes: {
          'xlink:href': addMedia(Uint8List.fromList(bytes)),
          'xlink:type': 'simple',
          'xlink:show': 'embed',
          'xlink:actuate': 'onLoad',
        },
      );
      w.writeEndElement();
      return w.toXml();
    }
    if (shape.preset == PmlShapePreset.connector) {
      (double, double) end(double dx, double dy) =>
          (x + cx + dx * cos + dy * sin, y + cy - dx * sin + dy * cos);
      final one = end(flipH ? cx : -cx, flipV ? cy : -cy);
      final two = end(flipH ? -cx : cx, flipV ? -cy : cy);
      start('line', size: false);
      w.writeAttribute('svg:x1', inches(one.$1));
      w.writeAttribute('svg:y1', inches(one.$2));
      w.writeAttribute('svg:x2', inches(two.$1));
      w.writeAttribute('svg:y2', inches(two.$2));
      writeText(w, shape);
      w.writeEndElement();
      return w.toXml();
    }

    var points = shape.path;
    var (across, down) = (shape.pathWidth ?? 0, shape.pathHeight ?? 0);
    if (PresetPaths.ofShape(shape, width * .75, height * .75) case final own?) {
      points = own;
      (across, down) = ((width * 9525).round(), (height * 9525).round());
    }
    (across, down) = (math.max(1, across), math.max(1, down));
    final free =
        shape.preset != PmlShapePreset.rect &&
        shape.preset != PmlShapePreset.ellipse &&
        points.isNotEmpty;
    final line =
        free &&
        shape.fillColor.isEmpty &&
        shape.gradient == null &&
        !points.any((point) => point.close);
    if (line) {
      // Only these can have arrows at their ends.
      start('path');
      w.writeAttribute('svg:viewBox', '0 0 $across $down');
      w.writeAttribute(
        'svg:d',
        [
          for (final point in points)
            '${point.move ? 'M' : 'L'}'
                '${flipH ? across - point.x : point.x} '
                '${flipV ? down - point.y : point.y}',
        ].join(),
      );
      writeText(w, shape);
      w.writeEndElement();
      return w.toXml();
    }
    start('custom-shape');
    writeText(w, shape);
    w.writeEmptyElement(
      'enhanced-geometry',
      prefix: 'draw',
      attributes: {
        if (flipH) 'draw:mirror-horizontal': 'true',
        if (flipV) 'draw:mirror-vertical': 'true',
        if (free) ...{
          'svg:viewBox': '0 0 $across $down',
          'draw:type': 'non-primitive',
          'draw:enhanced-path': _path(points),
        } else ...{
          'svg:viewBox': '0 0 21600 21600',
          ...(shape.preset == PmlShapePreset.ellipse
              ? const {
                  'draw:type': 'ellipse',
                  'draw:text-areas': '3163 3163 18437 18437',
                  'draw:enhanced-path': 'U 10800 10800 10800 10800 0 360 Z N',
                }
              : const {
                  'draw:type': 'rectangle',
                  'draw:enhanced-path':
                      'M 0 0 L 21600 0 21600 21600 0 21600 0 0 Z N',
                }),
        },
      },
    );
    w.writeEndElement();
    return w.toXml();
  }

  static String _path(List<PmlPathPoint> points) {
    final parts = <List<PmlPathPoint>>[];
    for (final point in points) {
      if (point.move || parts.isEmpty) parts.add([]);
      parts.last.add(point);
    }
    // Twice the area, below zero in the other direction.
    double area(List<PmlPathPoint> part) {
      final corners = part.where((point) => !point.close).toList();
      var sum = 0.0;
      for (final (index, a) in corners.indexed) {
        final b = corners[(index + 1) % corners.length];
        sum += a.x.toDouble() * b.y - b.x.toDouble() * a.y;
      }
      return sum;
    }

    final path = StringBuffer();
    double? around;
    for (final part in parts) {
      final own = area(part);
      // One in the other direction is a hole, all others lie on top.
      if (around != null && own * around >= 0) path.write('N ');
      if (around == null || own * around >= 0) around = own;
      for (final point in part) {
        path.write(
          point.close
              ? 'Z '
              : '${point.move ? 'M' : 'L'} ${point.x} ${point.y} ',
        );
      }
    }
    return (path..write('N')).toString();
  }

  // Looks.

  String _style(String prefix, String family, void Function(XmlWriter w) body) {
    final w = XmlWriter()
      ..writeStartElement('style', prefix: 'style')
      ..writeAttribute('style:family', family);
    body(w);
    w.writeEndElement();
    return _styles.putIfAbsent(
      w.toXml(),
      () => '$stylePrefix$prefix${_styles.length + 1}',
    );
  }

  static String? _color(String color) =>
      RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(color)
      ? '#${color.toLowerCase()}'
      : null;

  /// The name of the style of a shape: its fill, its lines and the place of its
  /// text.
  String styleOf(PmlShape shape, {bool prints = true}) =>
      _style('gr', 'graphic', (w) {
        final fill = _color(shape.fillColor);
        final gradient = switch (shape.gradient) {
          final gradient? when gradient.stops.isNotEmpty => _gradient(gradient),
          _ => null,
        };
        final stroke = _color(shape.strokeColor);
        final insets = shape.textInsets;
        final align = shape.richText.firstOrNull?.align ?? shape.textAlign;
        w.writeEmptyElement(
          'graphic-properties',
          prefix: 'style',
          attributes: {
            if (shape.visual != null)
              'draw:fill': 'none'
            else if (gradient != null) ...{
              'draw:fill': 'gradient',
              'draw:fill-gradient-name': gradient,
            } else if (fill != null) ...{
              'draw:fill': 'solid',
              'draw:fill-color': fill,
              if (shape.fillOpacity < 1)
                'draw:opacity':
                    '${(shape.fillOpacity * 100).clamp(0, 100).round()}%',
            } else
              'draw:fill': 'none',
            if (stroke == null)
              'draw:stroke': 'none'
            else ...{
              if (_dash(shape) case final dash?) ...{
                'draw:stroke': 'dash',
                'draw:stroke-dash': dash,
              } else
                'draw:stroke': 'solid',
              'svg:stroke-width': _points(shape.strokeWidth),
              'svg:stroke-color': stroke,
              for (final (end, side) in [
                (shape.lineStart, 'start'),
                (shape.lineEnd, 'end'),
              ])
                if (end != PmlLineEnd.none) ...{
                  'draw:marker-$side': _marker(end),
                  'draw:marker-$side-width': _points(
                    math.max(3 * shape.strokeWidth, 5),
                  ),
                  if (end == PmlLineEnd.oval || end == PmlLineEnd.diamond)
                    'draw:marker-$side-center': 'true',
                },
            },
            'draw:textarea-vertical-align': switch (shape.displayTextAnchor) {
              PmlTextAnchor.top => 'top',
              PmlTextAnchor.center => 'middle',
              PmlTextAnchor.bottom => 'bottom',
            },
            'draw:textarea-horizontal-align': shape.wrapsText
                ? 'justify'
                : switch (align) {
                    PmlTextAlign.center => 'center',
                    PmlTextAlign.right => 'right',
                    _ => 'left',
                  },
            'draw:auto-grow-height': 'false',
            'fo:wrap-option': shape.wrapsText ? 'wrap' : 'no-wrap',
            'fo:padding-top': _points(insets.top),
            'fo:padding-bottom': _points(insets.bottom),
            'fo:padding-left': _points(insets.left),
            'fo:padding-right': _points(insets.right),
            if (!prints) 'style:print-content': 'false',
          },
        );
      });

  /// The style for the dashes of a line.
  String? _dash(PmlShape shape) {
    final dashes = DrawingLineStyle.openDocumentDashes(shape.strokeDashes);
    return dashes == null ? null : _define('Dash', 'stroke-dash', '$dashes/>');
  }

  /// The name of a definition that looks like this.
  String _define(String kind, String element, String look) {
    for (var i = 1; ; i++) {
      final name = '$stylePrefix${kind}_20_$i';
      final known = _definitions[name];
      if (known != null && !known.endsWith(' $look')) continue;
      _definitions[name] =
          '<draw:$element draw:name="$name" draw:display-name="$kind $i" $look';
      return name;
    }
  }

  static const _markers = {
    PmlLineEnd.triangle: ('Arrow', '0 0 20 30', 'M10 0l-10 30h20z'),
    PmlLineEnd.arrow: (
      'Open Arrow',
      '0 0 100 100',
      'M50 0l50 85-13 15-28-48v48h-18v-48l-28 48-13-15z',
    ),
    PmlLineEnd.stealth: (
      'Stealth Arrow',
      '0 0 100 100',
      'M50 0l50 100-50-40-50 40z',
    ),
    PmlLineEnd.diamond: ('Diamond', '0 0 100 100', 'M50 0l50 50-50 50-50-50z'),
    PmlLineEnd.oval: (
      'Oval',
      '0 0 100 100',
      'M100 50c0 28-22 50-50 50s-50-22-50-50 22-50 50-50 50 22 50 50z',
    ),
  };

  /// The name of a style, whose spaces have a number.
  static String _named(String name) => name.replaceAll(' ', '_20_');

  String _marker(PmlLineEnd end) {
    final (name, box, path) = _markers[end]!;
    _definitions[name] =
        '<draw:marker draw:name="${_named(name)}" draw:display-name="$name" '
        'svg:viewBox="$box" svg:d="$path"/>';
    return _named(name);
  }

  String _gradient(PmlGradientFill gradient) {
    var stops = [
      for (final stop in gradient.stops)
        (stop.position.clamp(0.0, 1.0), _color(stop.color) ?? '#ffffff'),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    // Round ones go from the edge to the middle.
    if (gradient.radial) {
      stops = [for (final (at, color) in stops.reversed) (1 - at, color)];
    }
    // A color before the first one is that of the border.
    final angle = (90 - gradient.angleDegrees) % 360;
    final look =
        'draw:style="${gradient.radial ? 'radial' : 'linear'}" '
        '${gradient.radial ? 'draw:cx="50%" draw:cy="50%" ' : ''}'
        'draw:start-color="${stops.first.$2}" '
        'draw:end-color="${stops.last.$2}" '
        'draw:start-intensity="100%" draw:end-intensity="100%" '
        'draw:angle="${angle.toStringAsFixed(1)}deg" draw:border="0%">'
        '${[for (final (at, color) in stops) '<loext:gradient-stop svg:offset="${at.toStringAsFixed(4)}" loext:color-type="rgb" loext:color-value="$color"/>'].join()}'
        '</draw:gradient>';
    return _define('Gradient', 'gradient', look);
  }

  // Text.

  /// The paragraphs of a shape, with its lists.
  void writeText(XmlWriter w, PmlShape shape) {
    if (shape.text.isEmpty && shape.richText.isEmpty) return;
    var paragraphs = shape.resolvedRichText;
    if (paragraphs.isEmpty) {
      paragraphs = [
        for (final line in shape.text.split(RegExp('\r\n?|\n')))
          PmlTextParagraph(
            runs: [PmlTextRun(text: line)],
            align: shape.textAlign,
            rightToLeft: shape.rightToLeft ?? false,
          ),
      ];
    }
    final markers = PmlNumbering.markersOf(paragraphs);
    final numbers = PmlNumbering.numbersOf(paragraphs);
    String? open;
    void end(int depth) {
      for (var i = 0; i < depth; i++) {
        w
          ..writeEndElement()
          ..writeEndElement();
      }
    }

    var depth = 0;
    for (final (index, paragraph) in paragraphs.indexed) {
      final marker = markers[index];
      final style = marker == null
          ? null
          : _list(shape, paragraph, marker, numbers[index] != null);
      if (style == null || style != open) {
        if (open != null) end(depth);
        open = style;
        if (style != null) {
          depth = paragraph.level.clamp(0, 9) + 1;
          for (var level = 1; level <= depth; level++) {
            w.writeStartElement('list', prefix: 'text');
            if (level == 1) w.writeAttribute('text:style-name', style);
            w.writeStartElement('list-item', prefix: 'text');
            if (level == depth && numbers[index] != null) {
              w.writeAttribute('text:start-value', '${numbers[index]}');
            }
          }
        }
      } else {
        w
          ..writeEndElement()
          ..writeStartElement('list-item', prefix: 'text');
        // One of another kind that looks the same begins again.
        if (numbers[index] case final number?
            when number != (numbers[index - 1] ?? number) + 1) {
          w.writeAttribute('text:start-value', '$number');
        }
      }
      _writeParagraph(w, shape, paragraph, listed: style != null);
    }
    if (open != null) end(depth);
  }

  /// The style of the list that [paragraph] is in.
  String _list(
    PmlShape shape,
    PmlTextParagraph paragraph,
    String marker,
    bool numbered,
  ) {
    final run = paragraph.runs.firstWhere((run) => run.text.isNotEmpty);
    final symbol = numbered
        ? null
        : PmlNumbering.symbol(marker, paragraph.bulletFont);
    final color = _color(
      paragraph.bulletColor ??
          (run.color.isNotEmpty ? run.color : paragraph.defaultColor),
    );
    final side = paragraph.rightToLeft
        ? paragraph.marginRightPt
        : paragraph.marginLeftPt;
    final hang = math.max(0.0, -paragraph.indentPt);
    final w = XmlWriter()
      ..writeStartElement('list-style', prefix: 'text')
      ..writeStartElement(
        'list-level-style-${numbered ? 'number' : 'bullet'}',
        prefix: 'text',
      )
      ..writeAttribute('text:level', '${paragraph.level.clamp(0, 9) + 1}');
    if (numbered) {
      final (before, after) = paragraph.numbering!.around;
      if (before.isNotEmpty) w.writeAttribute('style:num-prefix', before);
      if (after.isNotEmpty) w.writeAttribute('style:num-suffix', after);
      w.writeAttribute('style:num-format', paragraph.numbering!.openDocument);
    } else {
      w.writeAttribute('text:bullet-char', symbol ?? marker);
    }
    w
      ..writeEmptyElement(
        'list-level-properties',
        prefix: 'style',
        attributes: {
          'text:space-before': _points(math.max(0, side - hang)),
          'text:min-label-width': _points(hang),
          if (hang == 0) 'text:min-label-distance': _points(3),
        },
      )
      ..writeEmptyElement(
        'text-properties',
        prefix: 'style',
        attributes: {
          if (symbol == null && !numbered)
            'fo:font-family': ?paragraph.bulletFont,
          'fo:color': ?color,
          'fo:font-size': '100%',
        },
      )
      ..writeEndElement()
      ..writeEndElement();
    return _styles.putIfAbsent(
      w.toXml(),
      () => '${stylePrefix}L${_styles.length + 1}',
    );
  }

  void _writeParagraph(
    XmlWriter w,
    PmlShape shape,
    PmlTextParagraph paragraph, {
    bool listed = false,
  }) {
    String space(double points, double ratio) => _points(
      points > 0
          ? points
          : ratio * (shape.fontSizePt > 0 ? shape.fontSizePt : fontSize),
    );
    w.writeStartElement('p', prefix: 'text');
    w.writeAttribute(
      'text:style-name',
      _style('P', 'paragraph', (w) {
        w.writeEmptyElement(
          'paragraph-properties',
          prefix: 'style',
          attributes: {
            'fo:text-align': switch (paragraph.align) {
              PmlTextAlign.center => 'center',
              PmlTextAlign.justify => 'justify',
              PmlTextAlign.right => 'right',
              PmlTextAlign.left => 'left',
            },
            'style:writing-mode': paragraph.rightToLeft ? 'rl-tb' : 'lr-tb',
            // The style of a list has its places.
            if (!listed) ...{
              if (paragraph.marginLeftPt != 0 || paragraph.indentPt != 0) ...{
                'fo:margin-left': _points(paragraph.marginLeftPt),
                'fo:text-indent': _points(paragraph.indentPt),
              },
              if (paragraph.marginRightPt != 0)
                'fo:margin-right': _points(paragraph.marginRightPt),
            },
            'fo:margin-top': space(
              paragraph.spaceBeforePt,
              paragraph.spaceBeforeLineRatio,
            ),
            'fo:margin-bottom': space(
              paragraph.spaceAfterPt,
              paragraph.spaceAfterLineRatio,
            ),
            if (paragraph.lineSpacingPt case final fixed?)
              'fo:line-height': _points(fixed)
            else if (paragraph.lineSpacing != 1)
              'fo:line-height': '${(paragraph.lineSpacing * 100).round()}%',
          },
        );
      }),
    );
    for (final run in paragraph.runs) {
      if (run.text.isEmpty) continue;
      if (shape.hyperlinkUrl.isNotEmpty) {
        w.writeStartElement('a', prefix: 'text');
        w.writeAttribute('xlink:href', shape.hyperlinkUrl);
      }
      w.writeStartElement('span', prefix: 'text');
      w.writeAttribute('text:style-name', _letters(shape, paragraph, run));
      writeOdfText(w, run.text);
      w.writeEndElement();
      if (shape.hyperlinkUrl.isNotEmpty) w.writeEndElement();
    }
    w.writeEndElement();
  }

  String _letters(PmlShape shape, PmlTextParagraph paragraph, PmlTextRun run) =>
      _style('T', 'text', (w) {
        double size() {
          for (final size in [
            run.fontSizePt,
            paragraph.defaultFontSizePt,
            shape.fontSizePt,
          ]) {
            if (size > 0) return size * shape.textScale;
          }
          return fontSize;
        }

        String first(List<String> choices) =>
            choices.where((choice) => choice.isNotEmpty).firstOrNull ?? '';
        final family = first([
          run.fontFamily,
          paragraph.defaultFontFamily,
          font,
        ]);
        final color = _color(
          first([run.color, paragraph.defaultColor, shape.textColor]),
        );
        w.writeEmptyElement(
          'text-properties',
          prefix: 'style',
          attributes: {
            for (final (prefix, suffix) in const [
              ('fo', ''),
              ('style', '-asian'),
              ('style', '-complex'),
            ]) ...{
              if (family.isNotEmpty) '$prefix:font-family$suffix': family,
              '$prefix:font-size$suffix': '${_number(size())}pt',
              '$prefix:font-weight$suffix': run.bold ? 'bold' : 'normal',
              '$prefix:font-style$suffix': run.italic ? 'italic' : 'normal',
            },
            'fo:color': ?color,
            if (run.underline) ...{
              'style:text-underline-style': 'solid',
              'style:text-underline-width': 'auto',
              'style:text-underline-color': 'font-color',
            },
            if (run.strike) 'style:text-line-through-style': 'solid',
            if (run.letterSpacingPt ?? paragraph.defaultLetterSpacingPt
                case final spacing?)
              'fo:letter-spacing': '${_number(spacing)}pt',
            if (run.baseline != 0)
              'style:text-position': '${(run.baseline * 100).round()}% 67%',
          },
        );
      });

  static String _number(double value) =>
      value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
}
