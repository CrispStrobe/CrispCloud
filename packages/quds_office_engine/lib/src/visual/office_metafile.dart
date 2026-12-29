import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../office/office_text_encoding.dart';
import 'office_dib.dart';
import 'office_emf_bitmap.dart';

/// A step of an outline: `M`, `L`, `C` or `Z` with the points it needs.
typedef MetafileStep = ({String op, List<double> at});

/// An outline that limits where is drawn.
class MetafileClip {
  const MetafileClip(this.steps, {this.evenOdd = false, this.box});

  final List<MetafileStep> steps;
  final bool evenOdd;

  /// Set if this is an upright rectangle.
  final math.Rectangle<double>? box;
}

/// A line around a shape.
typedef MetafileStroke = ({
  String color,
  double width,
  List<double> dashes,
  bool round,
});

/// Something that a metafile draws. Marks lie in the space of its frame.
sealed class MetafileMark {
  const MetafileMark(this.clips);

  /// The outlines that all contain what is seen.
  final List<MetafileClip> clips;
}

/// A filled or stroked outline.
class MetafileShape extends MetafileMark {
  const MetafileShape(
    this.steps,
    super.clips, {
    this.fill,
    this.evenOdd = false,
    this.stroke,
  });

  final List<MetafileStep> steps;
  final String? fill;
  final bool evenOdd;
  final MetafileStroke? stroke;
}

/// A picture as PNG.
class MetafileImage extends MetafileMark {
  const MetafileImage(this.png, this.place, super.clips);

  final Uint8List png;
  final math.Rectangle<double> place;
}

/// Letters on a base line that begins, has its middle or ends at a point.
class MetafileText extends MetafileMark {
  const MetafileText(
    this.text,
    this.x,
    this.y,
    this.size,
    super.clips, {
    required this.color,
    required this.family,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
    this.angle = 0,
    this.anchor = 0,
  });

  final String text;
  final double x, y, size;
  final String color, family;
  final bool bold, italic, underline, strike;

  /// In degrees, with the clock.
  final double angle;

  /// 0 for the start, .5 for the middle and 1 for the end.
  final double anchor;
}

/// The drawing in a WMF or EMF picture, as people know it from clip art and
/// logos in old files. What is not known of it is left out, so that the rest
/// can be seen; the bytes of the file stay the truth.
class OfficeMetafile {
  OfficeMetafile._(this.left, this.top, this.width, this.height, this.marks);

  /// The frame of the picture.
  final double left, top, width, height;
  final List<MetafileMark> marks;

  static const _maxBytes = 32 * 1024 * 1024;
  static final _known = Expando<({OfficeMetafile? drawing})>();

  /// Whether [bytes] are a Windows metafile, with or without a frame.
  static bool isWmf(Uint8List bytes) {
    if (bytes.length < 18) return false;
    final data = ByteData.sublistView(bytes);
    if (data.getUint32(0, Endian.little) == 0x9AC6CDD7) {
      return bytes.length >= 40;
    }
    return const {1, 2}.contains(data.getUint16(0, Endian.little)) &&
        data.getUint16(2, Endian.little) == 9 &&
        const {0x100, 0x300}.contains(data.getUint16(4, Endian.little));
  }

  /// The WMF file [bytes] with a head that names its [frame], from the left
  /// to the bottom. Files have one, but pictures inside of others do not.
  static Uint8List framed(Uint8List bytes, List<int> frame) {
    if (ByteData.sublistView(bytes).getUint32(0, Endian.little) == 0x9AC6CDD7) {
      return bytes;
    }
    final [left, top, right, bottom] = frame;
    final wide = (right - left).abs();
    final high = (bottom - top).abs();
    if (frame.any((side) => side.abs() > 32767) || wide == 0 || high == 0) {
      return bytes;
    }
    final head = ByteData(22)
      ..setUint32(0, 0x9AC6CDD7, Endian.little)
      ..setInt16(6, left, Endian.little)
      ..setInt16(8, top, Endian.little)
      ..setInt16(10, right, Endian.little)
      ..setInt16(12, bottom, Endian.little)
      // Pictures in office files are measured in twips or finer.
      ..setUint16(14, 1440, Endian.little);
    var sum = 0;
    for (var i = 0; i < 20; i += 2) {
      sum ^= head.getUint16(i, Endian.little);
    }
    head.setUint16(20, sum, Endian.little);
    return Uint8List.fromList([...head.buffer.asUint8List(), ...bytes]);
  }

  /// Whether [bytes] are a picture that this class may be able to draw.
  static bool hasSignature(Uint8List bytes) =>
      OfficeEmfBitmap.hasSignature(bytes) || isWmf(bytes);

  /// The kind of the file [bytes], or null if it is no metafile.
  static String? mimeOf(Uint8List bytes) => OfficeEmfBitmap.hasSignature(bytes)
      ? 'image/x-emf'
      : isWmf(bytes)
      ? 'image/x-wmf'
      : null;

  /// The drawing in [bytes], or null if there is none that is understood. The
  /// answer is kept as long as the bytes are.
  static OfficeMetafile? of(Uint8List bytes) =>
      (_known[bytes] ??= (drawing: _read(bytes))).drawing;

  static OfficeMetafile? _read(Uint8List bytes) {
    if (bytes.length > _maxBytes) return null;
    try {
      if (OfficeEmfBitmap.hasSignature(bytes)) return _EmfPlayer(bytes).play();
      if (isWmf(bytes)) return _WmfPlayer(bytes).play();
    } on FormatException {
      return null;
    }
    return null;
  }

  /// This as an SVG file with a longest side of 1024.
  Uint8List toSvg() {
    final scale = 1024 / math.max(width, height);
    String n(double value) {
      final text = value.toStringAsFixed(2);
      return text.contains('.')
          ? text.replaceFirst(RegExp(r'\.?0+$'), '')
          : text;
    }

    String x(double value) => n((value - left) * scale);
    String y(double value) => n((value - top) * scale);
    String path(List<MetafileStep> steps) => [
      for (final (:op, :at) in steps)
        '$op${[for (var i = 0; i + 1 < at.length; i += 2) '${x(at[i])} ${y(at[i + 1])}'].join(' ')}',
    ].join();
    final out = StringBuffer(
      '<svg xmlns="http://www.w3.org/2000/svg" '
      'viewBox="0 0 ${n(width * scale)} ${n(height * scale)}">',
    );
    final names = Map<MetafileClip, int>.identity();
    for (final mark in marks) {
      for (final clip in mark.clips) {
        if (names.containsKey(clip)) continue;
        names[clip] = names.length;
        out.write(
          '<clipPath id="c${names[clip]}"><path d="${path(clip.steps)}"'
          '${clip.evenOdd ? ' clip-rule="evenodd"' : ''}/></clipPath>',
        );
      }
    }
    for (final mark in marks) {
      for (final clip in mark.clips) {
        out.write('<g clip-path="url(#c${names[clip]})">');
      }
      switch (mark) {
        case MetafileShape(:final steps, :final fill, :final stroke):
          out.write(
            '<path d="${path(steps)}" fill="${fill == null ? 'none' : '#$fill'}"',
          );
          if (mark.evenOdd) out.write(' fill-rule="evenodd"');
          if (stroke != null) {
            // Hair lines stay visible.
            final wide = math.max(stroke.width * scale, .75);
            out.write(' stroke="#${stroke.color}" stroke-width="${n(wide)}"');
            if (stroke.round) {
              out.write(' stroke-linecap="round" stroke-linejoin="round"');
            }
            if (stroke.dashes.isNotEmpty) {
              final dashes = stroke.dashes.map((part) => n(part * wide));
              out.write(' stroke-dasharray="${dashes.join(' ')}"');
            }
          }
          out.write('/>');
        case MetafileImage(:final png, :final place):
          out.write(
            '<image x="${x(place.left)}" y="${y(place.top)}" '
            'width="${n(place.width * scale)}" '
            'height="${n(place.height * scale)}" preserveAspectRatio="none" '
            'href="data:image/png;base64,${base64Encode(png)}"/>',
          );
        case MetafileText():
          const escape = HtmlEscape();
          final (atX, atY) = (x(mark.x), y(mark.y));
          out.write(
            '<text x="$atX" y="$atY" font-size="${n(mark.size * scale)}" '
            'font-family="${escape.convert(mark.family)}" '
            'fill="#${mark.color}"',
          );
          if (mark.bold) out.write(' font-weight="700"');
          if (mark.italic) out.write(' font-style="italic"');
          if (mark.underline || mark.strike) {
            out.write(
              ' text-decoration="${mark.underline ? 'underline' : 'line-through'}"',
            );
          }
          if (mark.anchor > 0) {
            out.write(' text-anchor="${mark.anchor == 1 ? 'end' : 'middle'}"');
          }
          if (mark.angle != 0) {
            out.write(' transform="rotate(${n(mark.angle)} $atX $atY)"');
          }
          out.write('>${escape.convert(mark.text)}</text>');
      }
      for (final _ in mark.clips) {
        out.write('</g>');
      }
    }
    out.write('</svg>');
    return utf8.encode(out.toString());
  }
}

class _Bytes {
  _Bytes(this.bytes) : _data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData _data;

  int get length => bytes.length;

  void _check(int at, int size) {
    if (at < 0 || at + size > bytes.length) {
      throw const FormatException('A metafile ends too early.');
    }
  }

  int u8(int at) {
    _check(at, 1);
    return bytes[at];
  }

  int u16(int at) {
    _check(at, 2);
    return _data.getUint16(at, Endian.little);
  }

  int i16(int at) => u16(at).toSigned(16);

  int u32(int at) {
    _check(at, 4);
    return _data.getUint32(at, Endian.little);
  }

  int i32(int at) => u32(at).toSigned(32);

  double f32(int at) {
    _check(at, 4);
    final value = _data.getFloat32(at, Endian.little);
    if (!value.isFinite) throw const FormatException('Not a number.');
    return value;
  }

  Uint8List part(int at, int size) {
    if (size < 0) throw const FormatException('A negative size.');
    _check(at, size);
    return Uint8List.sublistView(bytes, at, at + size);
  }
}

class _Pen {
  const _Pen(
    this.color,
    this.width, {
    this.none = false,
    this.dashes = const [],
    this.round = true,
  });

  final String color;
  final double width;
  final bool none, round;
  final List<double> dashes;

  /// Dashes in widths of the line, for the styles from 0 to 4.
  static List<double> dashesOf(int style) => switch (style) {
    1 => const [4, 2],
    2 => const [1, 2],
    3 => const [4, 2, 1, 2],
    4 => const [4, 2, 1, 2, 1, 2],
    _ => const [],
  };
}

class _Brush {
  const _Brush(this.color);

  /// Null for a brush that paints nothing.
  final String? color;
}

class _Font {
  const _Font({
    this.family = 'Arial',
    this.height = 0,
    this.angle = 0,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
    this.charSet = 0,
  });

  final String family;

  /// The size of the letters, or, if above zero, that of their lines.
  final double height;

  /// In degrees, against the clock.
  final double angle;
  final bool bold, italic, underline, strike;
  final int charSet;

  double get em => height < 0
      ? -height
      : height == 0
      ? 12
      : height / 1.15;
}

class _Palette {
  const _Palette(this.colors);

  final List<String> colors;
}

/// An object that is only kept because it has a number.
class _Other {
  const _Other();
}

class _State {
  _State();

  _State.of(_State other)
    : windowX = other.windowX,
      windowY = other.windowY,
      windowWidth = other.windowWidth,
      windowHeight = other.windowHeight,
      viewX = other.viewX,
      viewY = other.viewY,
      viewWidth = other.viewWidth,
      viewHeight = other.viewHeight,
      mapMode = other.mapMode,
      world = other.world,
      x = other.x,
      y = other.y,
      pen = other.pen,
      brush = other.brush,
      font = other.font,
      palette = other.palette,
      textColor = other.textColor,
      ground = other.ground,
      opaque = other.opaque,
      textAlign = other.textAlign,
      evenOdd = other.evenOdd,
      hidden = other.hidden,
      clockwise = other.clockwise,
      clips = other.clips;

  double windowX = 0, windowY = 0, windowWidth = 1, windowHeight = 1;
  double viewX = 0, viewY = 0, viewWidth = 1, viewHeight = 1;
  int mapMode = 1;
  List<double> world = const [1, 0, 0, 1, 0, 0];
  double x = 0, y = 0;
  _Pen pen = const _Pen('000000', 0);
  _Brush brush = const _Brush('FFFFFF');
  _Font font = const _Font();
  _Palette? palette;
  int textColor = 0, ground = 0xFFFFFF, textAlign = 0;
  bool opaque = true, evenOdd = true, clockwise = false;

  /// Whether what is drawn changes nothing.
  bool hidden = false;

  /// Null if nothing can be seen any more.
  List<MetafileClip>? clips = const [];
}

typedef _Point = ({double x, double y});

abstract class _Player {
  _Player(Uint8List bytes) : input = _Bytes(bytes);

  final _Bytes input;
  var state = _State();
  final saved = <_State>[];
  final marks = <MetafileMark>[];

  /// The outline that is being made, or that waits for its use.
  List<MetafileStep>? outline;
  var recording = false;
  var _points = 0;

  /// The last line, if another one can go on from its end.
  ({MetafileShape shape, _Pen pen})? _line;

  /// A picture of black and white that is waiting for its colors.
  ({OfficeDib mask, math.Rectangle<double> place, List<MetafileClip> clips})?
  _mask;

  /// From what the records say to the space of the frame.
  List<double> get matrix;

  static const _maxMarks = 100000;
  static const _maxPoints = 1000000;

  _Point at(double x, double y) {
    final m = matrix;
    final point = (
      x: m[0] * x + m[2] * y + m[4],
      y: m[1] * x + m[3] * y + m[5],
    );
    if (++_points > _maxPoints ||
        !point.x.isFinite ||
        !point.y.isFinite ||
        point.x.abs() > 1e9 ||
        point.y.abs() > 1e9) {
      throw const FormatException('Too many or too large points.');
    }
    return point;
  }

  MetafileStep step(String op, List<double> points) => (
    op: op,
    at: [
      for (var i = 0; i + 1 < points.length; i += 2)
        ...() {
          final point = at(points[i], points[i + 1]);
          return [point.x, point.y];
        }(),
    ],
  );

  static const MetafileStep _close = (op: 'Z', at: []);

  double get scale {
    final m = matrix;
    return math.sqrt((m[0] * m[3] - m[1] * m[2]).abs());
  }

  String color(int value) {
    if (value >> 24 == 1) {
      return state.palette?.colors.elementAtOrNull(value & 0xFFFF) ?? '000000';
    }
    return [value & 0xFF, value >> 8 & 0xFF, value >> 16 & 0xFF]
        .map((part) => part.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  void add(MetafileMark mark) {
    _finishMask();
    _line = null;
    if (marks.length >= _maxMarks) {
      throw const FormatException('A metafile with too many parts.');
    }
    marks.add(mark);
  }

  void draw(List<MetafileStep> steps, {bool fill = true, bool stroke = true}) {
    if (recording) {
      outline!.addAll(steps);
      return;
    }
    final clips = state.clips;
    final pen = state.pen;
    final inside = fill ? state.brush.color : null;
    if (state.hidden ||
        clips == null ||
        steps.isEmpty ||
        inside == null && (!stroke || pen.none)) {
      return;
    }
    add(
      MetafileShape(
        steps,
        clips,
        fill: inside,
        evenOdd: state.evenOdd,
        stroke: stroke && !pen.none
            ? (
                color: pen.color,
                width: pen.width * scale,
                dashes: pen.dashes,
                round: pen.round,
              )
            : null,
      ),
    );
  }

  void moveTo(double x, double y) {
    state
      ..x = x
      ..y = y;
    if (recording) outline!.add(step('M', [x, y]));
  }

  void lineTo(double x, double y) {
    final before = _line;
    final to = step('L', [x, y]);
    final from = step('M', [state.x, state.y]);
    state
      ..x = x
      ..y = y;
    if (recording) {
      if (outline!.isEmpty) outline!.add(from);
      outline!.add(to);
      return;
    }
    final clips = state.clips;
    if (before != null &&
        _mask == null &&
        identical(before.pen, state.pen) &&
        identical(before.shape.clips, clips)) {
      final [endX, endY] = before.shape.steps.last.at;
      if (endX == from.at[0] && endY == from.at[1]) {
        before.shape.steps.add(to);
        return;
      }
    }
    final count = marks.length;
    draw([from, to], fill: false);
    if (marks.length > count) {
      if (marks.last case final MetafileShape shape) {
        _line = (shape: shape, pen: state.pen);
      }
    }
  }

  void box(
    double left,
    double top,
    double right,
    double bottom, {
    double roundX = 0,
    double roundY = 0,
    bool fill = true,
    bool stroke = true,
  }) {
    final (rx, ry) = (
      math.min(roundX.abs(), (right - left).abs() / 2) * (right - left).sign,
      math.min(roundY.abs(), (bottom - top).abs() / 2) * (bottom - top).sign,
    );
    if (rx == 0 || ry == 0) {
      draw(
        [
          step('M', [left, top]),
          step('L', [right, top]),
          step('L', [right, bottom]),
          step('L', [left, bottom]),
          _close,
        ],
        fill: fill,
        stroke: stroke,
      );
      return;
    }
    const k = 1 - .5522847498;
    draw(
      [
        step('M', [left + rx, top]),
        step('L', [right - rx, top]),
        step('C', [
          ...[right - rx * k, top, right, top + ry * k],
          ...[right, top + ry],
        ]),
        step('L', [right, bottom - ry]),
        step('C', [
          ...[right, bottom - ry * k, right - rx * k, bottom],
          ...[right - rx, bottom],
        ]),
        step('L', [left + rx, bottom]),
        step('C', [
          ...[left + rx * k, bottom, left, bottom - ry * k],
          ...[left, bottom - ry],
        ]),
        step('L', [left, top + ry]),
        step('C', [
          ...[left, top + ry * k, left + rx * k, top],
          ...[left + rx, top],
        ]),
        _close,
      ],
      fill: fill,
      stroke: stroke,
    );
  }

  void ellipse(double left, double top, double right, double bottom) => box(
    left,
    top,
    right,
    bottom,
    roundX: (right - left) / 2,
    roundY: (bottom - top) / 2,
  );

  /// A part of an ellipse between the rays to two points.
  void arc(
    List<double> frame,
    List<double> ends, {
    bool chord = false,
    bool pie = false,
    bool to = false,
  }) {
    final [left, top, right, bottom] = frame;
    final (cx, cy) = ((left + right) / 2, (top + bottom) / 2);
    final (rx, ry) = ((right - left).abs() / 2, (bottom - top).abs() / 2);
    if (rx == 0 || ry == 0) return;
    final from = math.atan2((ends[1] - cy) / ry, (ends[0] - cx) / rx);
    final until = math.atan2((ends[3] - cy) / ry, (ends[2] - cx) / rx);
    final m = matrix;
    final mirrored = m[0] * m[3] - m[1] * m[2] < 0;
    final clockwise = state.clockwise != mirrored;
    var turn = (clockwise ? until - from : from - until) % (2 * math.pi);
    if (turn < 1e-9) turn = 2 * math.pi;
    if (!clockwise) turn = -turn;
    final parts = math.max(1, (turn.abs() / (math.pi / 2)).ceil());
    final small = turn / parts;
    final k = 4 / 3 * math.tan(small / 4);
    double x(double angle) => cx + rx * math.cos(angle);
    double y(double angle) => cy + ry * math.sin(angle);
    final open = to || recording && outline!.isNotEmpty && to;
    final steps = [
      if (open && !recording) step('M', [state.x, state.y]),
      step(open ? 'L' : 'M', [x(from), y(from)]),
      for (var i = 0; i < parts; i++)
        () {
          final (a, b) = (from + i * small, from + (i + 1) * small);
          return step('C', [
            ...[
              x(a) - k * rx * math.sin(a),
              y(a) + k * ry * math.cos(a),
              x(b) + k * rx * math.sin(b),
              y(b) - k * ry * math.cos(b),
            ],
            ...[x(b), y(b)],
          ]);
        }(),
      if (pie) step('L', [cx, cy]),
      if (pie || chord) _close,
    ];
    draw(steps, fill: pie || chord);
    if (to) {
      state
        ..x = x(from + turn)
        ..y = y(from + turn);
    }
  }

  void poly(
    List<double> points, {
    bool closed = false,
    bool curves = false,
    bool to = false,
  }) {
    if (points.length < 2) return;
    final steps = <MetafileStep>[
      if (!to)
        step('M', points.sublist(0, 2))
      else if (!recording || outline!.isEmpty)
        step('M', [state.x, state.y]),
    ];
    final size = curves ? 6 : 2;
    for (var i = to ? 0 : 2; i + size <= points.length; i += size) {
      steps.add(step(curves ? 'C' : 'L', points.sublist(i, i + size)));
    }
    if (closed) steps.add(_close);
    draw(steps, fill: closed);
    if (to) {
      state
        ..x = points[points.length - 2]
        ..y = points.last;
    }
  }

  void polys(List<int> counts, List<double> points, {required bool closed}) {
    var i = 0;
    final steps = <MetafileStep>[];
    for (final count in counts) {
      for (var point = 0; point < count; point++, i += 2) {
        steps.add(step(point == 0 ? 'M' : 'L', points.sublist(i, i + 2)));
      }
      if (closed && count > 0) steps.add(_close);
    }
    draw(steps, fill: closed);
  }

  List<double> read(_Bytes data, int start, int count, {required bool wide}) {
    if (count < 0 || count * (wide ? 8 : 4) > data.length - start) {
      throw const FormatException('A metafile ends too early.');
    }
    return [
      for (var i = 0; i < 2 * count; i++)
        (wide ? data.i32(start + 4 * i) : data.i16(start + 2 * i)).toDouble(),
    ];
  }

  void save() {
    if (saved.length < 1000) saved.add(_State.of(state));
  }

  void restore(int which) {
    final index = which < 0 ? saved.length + which : which - 1;
    if (which == 0 || index < 0 || index >= saved.length) return;
    state = saved[index];
    saved.length = index;
  }

  void clipTo(MetafileClip clip) {
    final clips = state.clips;
    if (clips == null) return;
    final box = clip.box;
    if (box != null && clips.isNotEmpty) {
      if (clips.last.box case final last?) {
        // Two rectangles are one.
        final both = last.intersection(box);
        state.clips = both == null || both.width <= 0 || both.height <= 0
            ? null
            : [...clips.take(clips.length - 1), _clipOf(both)];
        return;
      }
    }
    if (clips.length >= 16) return;
    state.clips = box != null && (box.width <= 0 || box.height <= 0)
        ? null
        : [...clips, clip];
  }

  static MetafileClip _clipOf(math.Rectangle<double> box) => MetafileClip([
    (op: 'M', at: [box.left, box.top]),
    (op: 'L', at: [box.right, box.top]),
    (op: 'L', at: [box.right, box.bottom]),
    (op: 'L', at: [box.left, box.bottom]),
    _close,
  ], box: box);

  /// The upright rectangle around two corners.
  math.Rectangle<double> place(double x1, double y1, double x2, double y2) {
    final (a, b) = (at(x1, y1), at(x2, y2));
    return math.Rectangle.fromPoints(
      math.Point(a.x, a.y),
      math.Point(b.x, b.y),
    );
  }

  void clipBox(double left, double top, double right, double bottom) =>
      clipTo(_clipOf(place(left, top, right, bottom)));

  void paint(math.Rectangle<double> place, String color) {
    final clips = state.clips;
    if (state.hidden || clips == null) return;
    add(MetafileShape(_clipOf(place).steps, clips, fill: color));
  }

  /// Copies [picture] to the rectangle with the corners ([x], [y]) and
  /// ([x] + [width], [y] + [height]) in the way that [rop] says.
  void copy(
    OfficeDib? picture,
    double x,
    double y,
    double width,
    double height,
    int rop,
  ) {
    final clips = state.clips;
    if (clips == null || width == 0 || height == 0 || rop == 0x00AA0029) {
      return;
    }
    final to = place(x, y, x + width, y + height);
    if (rop == 0x00000042 || rop == 0x00FF0062) {
      paint(to, rop == 0x42 ? '000000' : 'FFFFFF');
      return;
    }
    if (picture == null) {
      if (state.brush.color case final color? when rop != 0x00550009) {
        paint(to, color);
      }
      return;
    }
    if (state.hidden) return;
    final (from, until) = (at(x, y), at(x + width, y + height));
    final shown = picture.flipped(
      across: until.x < from.x,
      down: until.y < from.y,
    );
    switch (rop) {
      case 0x008800C6:
        _finishMask();
        _mask = (mask: shown, place: to, clips: clips);
      case 0x00EE0086 || 0x00660046:
        final mask = _mask;
        if (mask != null && mask.place == to) {
          _mask = null;
          add(MetafileImage(shown.shownWhereDark(mask.mask).png(), to, clips));
        } else {
          add(
            MetafileImage(
              (rop == 0x00EE0086 ? shown.withoutDark() : shown).png(),
              to,
              clips,
            ),
          );
        }
      default:
        add(MetafileImage(shown.png(), to, clips));
    }
  }

  void _finishMask() {
    final mask = _mask;
    if (mask == null) return;
    _mask = null;
    marks.add(
      MetafileImage(mask.mask.withoutLight().png(), mask.place, mask.clips),
    );
  }

  /// Writes [text] at a point. [advances] are the widths of its letters.
  void write(String text, double x, double y, List<int> advances) {
    final font = state.font;
    final align = state.textAlign;
    if (align & 1 != 0) (x, y) = (state.x, state.y);
    final clips = state.clips;
    final known =
        advances.length >= text.length && advances.any((width) => width != 0);
    final total = known
        ? advances.take(text.length).fold(0, (sum, width) => sum + width)
        : 0;
    if (align & 1 != 0) state.x += total;
    final m = matrix;
    final size = font.em * math.sqrt(m[2] * m[2] + m[3] * m[3]);
    if (state.hidden ||
        clips == null ||
        text.trim().isEmpty ||
        size <= 0 ||
        !size.isFinite) {
      return;
    }
    final turned = m[1] == 0 ? 0.0 : math.atan2(m[1], m[0]) * 180 / math.pi;
    final angle = turned - font.angle;
    final along = angle * math.pi / 180;
    final wide = math.sqrt(m[0] * m[0] + m[1] * m[1]);
    // Letters stand on, under or over the line that is named.
    final down = switch (align & 24) {
      24 => 0.0,
      8 => -.21 * size,
      _ => .905 * size,
    };
    final start = at(x, y);
    final anchor = switch (align & 6) {
      6 => .5,
      2 => 1.0,
      _ => 0.0,
    };
    void put(String part, double offset, double anchor) => add(
      MetafileText(
        part,
        start.x + offset * math.cos(along) - down * math.sin(along),
        start.y + offset * math.sin(along) + down * math.cos(along),
        size,
        clips,
        color: color(state.textColor),
        family: font.family,
        bold: font.bold,
        italic: font.italic,
        underline: font.underline,
        strike: font.strike,
        angle: angle,
        anchor: anchor,
      ),
    );

    if (!known || text.runes.any((letter) => letter >= 0x0590)) {
      put(text, 0, anchor);
      return;
    }
    if (state.opaque && angle == 0) {
      final left = start.x - anchor * total * wide;
      final top = start.y + down - .905 * size;
      paint(
        math.Rectangle(left, top, total * wide, 1.115 * size),
        color(state.ground),
      );
    }
    // Words are where the file has them, whatever the font at hand is like.
    var offset = -anchor * total;
    for (final word in RegExp(r'\S+').allMatches(text)) {
      final before = advances
          .take(word.start)
          .fold(0, (sum, width) => sum + width);
      put(word[0]!, (offset + before) * wide, 0);
    }
    offset = 0;
  }

  String letters(Uint8List bytes) {
    final charSet = state.font.charSet;
    if (charSet == 204) {
      return String.fromCharCodes([
        for (final byte in bytes)
          switch (byte) {
            >= 0xC0 => 0x0410 + byte - 0xC0,
            0xA8 => 0x0401,
            0xB8 => 0x0451,
            _ => byte,
          },
      ]);
    }
    return (switch (charSet) {
      161 => OfficeTextEncoding.greek,
      177 => OfficeTextEncoding.hebrew,
      178 => OfficeTextEncoding.arabic,
      _ => OfficeTextEncoding.western,
    }).decode(bytes);
  }

  static _Pen penOf(int style, double width, String color) => _Pen(
    color,
    width.abs(),
    none: style & 0xF == 5,
    dashes: _Pen.dashesOf(style & 0xF),
  );

  _Brush brushOf(int style, int value) => switch (style) {
    1 => const _Brush(null),
    // Lines on a ground are seen as a color between both.
    2 => _Brush(_between(color(value), color(state.ground))),
    _ => _Brush(color(value)),
  };

  static String _between(String a, String b) => [
    for (var i = 0; i < 6; i += 2)
      ((int.parse(a.substring(i, i + 2), radix: 16) +
                  2 * int.parse(b.substring(i, i + 2), radix: 16)) ~/
              3)
          .toRadixString(16)
          .padLeft(2, '0'),
  ].join().toUpperCase();

  static _Font fontOf(_Bytes data, int start, {required bool wide}) {
    int number(int index) =>
        wide ? data.i32(start + 4 * index) : data.i16(start + 2 * index);
    final flags = start + (wide ? 20 : 10);
    final name = StringBuffer();
    for (var i = 0; i < 32; i++) {
      final at = flags + 8 + (wide ? 2 * i : i);
      if (at + (wide ? 2 : 1) > data.length) break;
      final letter = wide ? data.u16(at) : data.u8(at);
      if (letter == 0) break;
      name.writeCharCode(letter);
    }
    return _Font(
      family: name.isEmpty ? 'Arial' : '$name'.replaceFirst('@', ''),
      height: number(0).toDouble(),
      angle: number(2) / 10,
      bold: number(4) >= 600,
      italic: data.u8(flags) != 0,
      underline: data.u8(flags + 1) != 0,
      strike: data.u8(flags + 2) != 0,
      charSet: data.u8(flags + 3),
    );
  }

  static _Palette paletteOf(_Bytes data, int start, int count) => _Palette([
    for (var i = 0; i < math.min(count, 1024); i++)
      [
        for (var part = 0; part < 3; part++)
          data.u8(start + 4 * i + part).toRadixString(16).padLeft(2, '0'),
      ].join().toUpperCase(),
  ]);

  void use(Object? object) {
    switch (object) {
      case final _Pen pen:
        state.pen = pen;
      case final _Brush brush:
        state.brush = brush;
      case final _Font font:
        state.font = font;
    }
  }

  void _record(void Function() play) {
    try {
      play();
    } on FormatException {
      // One record that is not understood leaves the others as they are.
    }
  }

  OfficeMetafile? finish(double left, double top, double width, double height) {
    _finishMask();
    if (marks.isEmpty) return null;
    if (width <= 0 || height <= 0) {
      // Without a frame there is what is drawn.
      var (x1, y1, x2, y2) = (
        double.infinity,
        double.infinity,
        -double.infinity,
        -double.infinity,
      );
      void meet(double x, double y) {
        x1 = math.min(x1, x);
        y1 = math.min(y1, y);
        x2 = math.max(x2, x);
        y2 = math.max(y2, y);
      }

      for (final mark in marks) {
        switch (mark) {
          case MetafileShape(:final steps):
            for (final step in steps) {
              for (var i = 0; i + 1 < step.at.length; i += 2) {
                meet(step.at[i], step.at[i + 1]);
              }
            }
          case MetafileImage(:final place):
            meet(place.left, place.top);
            meet(place.right, place.bottom);
          case MetafileText(:final x, :final y, :final size):
            meet(x, y - size);
            meet(x + size, y);
        }
      }
      (left, top) = (x1, y1);
      (width, height) = (math.max(1, x2 - x1), math.max(1, y2 - y1));
    }
    return OfficeMetafile._(left, top, width, height, List.unmodifiable(marks));
  }
}

class _WmfPlayer extends _Player {
  _WmfPlayer(super.bytes);

  final _objects = <Object?>[];

  /// The size of the first window, which fills the frame of the picture.
  ({double width, double height})? _frame;
  var _sized = false;

  @override
  List<double> get matrix {
    final frame = _frame;
    final sx = !_sized || frame == null ? 1.0 : frame.width / state.windowWidth;
    final sy = !_sized || frame == null
        ? 1.0
        : frame.height / state.windowHeight;
    return [sx, 0, 0, sy, -state.windowX * sx, -state.windowY * sy];
  }

  void _create(Object object) {
    final free = _objects.indexOf(null);
    if (free >= 0) {
      _objects[free] = object;
    } else if (_objects.length < 65536) {
      _objects.add(object);
    }
  }

  void _window(double width, double height) {
    if (width == 0 || height == 0) return;
    state
      ..windowWidth = width
      ..windowHeight = height;
    if (!_sized || marks.isEmpty) {
      _frame = (width: width.abs(), height: height.abs());
    }
    _sized = true;
  }

  OfficeMetafile? play() {
    var pos = 0;
    var (width, height) = (0.0, 0.0);
    if (input.u32(0) == 0x9AC6CDD7) {
      state
        ..windowX = input.i16(6).toDouble()
        ..windowY = input.i16(8).toDouble();
      width = (input.i16(10) - input.i16(6)).abs().toDouble();
      height = (input.i16(12) - input.i16(8)).abs().toDouble();
      pos = 22;
    }
    pos += 18;
    while (pos + 6 <= input.length) {
      final size = 2 * input.u32(pos);
      final type = input.u16(pos + 4);
      if (size < 6 || type == 0) break;
      final data = _Bytes(input.part(pos, math.min(size, input.length - pos)));
      _record(() => _play(type, data));
      pos += size;
    }
    final frame = _frame;
    return finish(0, 0, frame?.width ?? width, frame?.height ?? height);
  }

  /// The two numbers at [at], of which the records have the second one first.
  (double, double) _pair(_Bytes data, int at) =>
      (data.i16(at + 2).toDouble(), data.i16(at).toDouble());

  void _play(int type, _Bytes data) {
    switch (type) {
      case 0x001E:
        save();
      case 0x0127:
        restore(data.i16(6));
      case 0x0102:
        state.opaque = data.u16(6) == 2;
      case 0x0104:
        state.hidden = data.u16(6) == 11;
      case 0x0106:
        state.evenOdd = data.u16(6) != 2;
      case 0x012E:
        state.textAlign = data.u16(6);
      case 0x0201:
        state.ground = data.u32(6);
      case 0x0209:
        state.textColor = data.u32(6);
      case 0x020B:
        final (x, y) = _pair(data, 6);
        state
          ..windowX = x
          ..windowY = y;
      case 0x020F:
        final (x, y) = _pair(data, 6);
        state
          ..windowX += x
          ..windowY += y;
      case 0x020C:
        final (width, height) = _pair(data, 6);
        _window(width, height);
      case 0x0410:
        final [downY, upY, downX, upX] = [
          for (var i = 0; i < 4; i++) data.i16(6 + 2 * i),
        ];
        if (downX != 0 && downY != 0) {
          _window(
            state.windowWidth * upX / downX,
            state.windowHeight * upY / downY,
          );
        }
      case 0x0213:
        final (x, y) = _pair(data, 6);
        lineTo(x, y);
      case 0x0214:
        final (x, y) = _pair(data, 6);
        moveTo(x, y);
      case 0x02FA:
        _create(
          _Player.penOf(
            data.u16(6),
            data.i16(8).toDouble(),
            color(data.u32(12)),
          ),
        );
      case 0x02FC:
        _create(brushOf(data.u16(6), data.u32(8)));
      case 0x02FB:
        _create(_Player.fontOf(data, 6, wide: false));
      case 0x00F7:
        _create(_Player.paletteOf(data, 10, data.u16(8)));
      case 0x0142:
        // A brush that is a picture paints with its mean color.
        _create(
          _Brush(OfficeDib.decode(data.part(10, data.length - 10))?.mean),
        );
      case 0x01F9 || 0x00F8 || 0x02FD || 0x06FE || 0x06FF:
        _create(const _Other());
      case 0x0234:
        if (_objects.elementAtOrNull(data.u16(6)) case final _Palette palette) {
          state.palette = palette;
        }
      case 0x012D:
        use(_objects.elementAtOrNull(data.u16(6)));
      case 0x01F0:
        final index = data.u16(6);
        if (index < _objects.length) _objects[index] = null;
      case 0x012C:
        if (data.u16(6) == 0) state.clips = const [];
      case 0x0324 || 0x0325:
        poly(read(data, 8, data.u16(6), wide: false), closed: type == 0x0324);
      case 0x0538:
        final count = data.u16(6);
        final counts = [for (var i = 0; i < count; i++) data.u16(8 + 2 * i)];
        final all = counts.fold(0, (sum, size) => sum + size);
        polys(
          counts,
          read(data, 8 + 2 * count, all, wide: false),
          closed: true,
        );
      case 0x0416 || 0x0418 || 0x041B:
        final (right, bottom) = _pair(data, 6);
        final (left, top) = _pair(data, 10);
        switch (type) {
          case 0x0416:
            clipBox(left, top, right, bottom);
          case 0x0418:
            ellipse(left, top, right, bottom);
          default:
            box(left, top, right, bottom);
        }
      case 0x061C:
        final (roundX, roundY) = _pair(data, 6);
        final (right, bottom) = _pair(data, 10);
        final (left, top) = _pair(data, 14);
        box(left, top, right, bottom, roundX: roundX / 2, roundY: roundY / 2);
      case 0x0817 || 0x081A || 0x0830:
        final (endX, endY) = _pair(data, 6);
        final (startX, startY) = _pair(data, 10);
        final (right, bottom) = _pair(data, 14);
        final (left, top) = _pair(data, 18);
        arc(
          [left, top, right, bottom],
          [startX, startY, endX, endY],
          pie: type == 0x081A,
          chord: type == 0x0830,
        );
      case 0x0521:
        final count = data.u16(6);
        final (x, y) = _pair(data, 8 + count + (count & 1));
        write(letters(data.part(8, count)), x, y, const []);
      case 0x0A32:
        final (x, y) = _pair(data, 6);
        final count = data.u16(10);
        final flags = data.u16(12);
        var pos = 14;
        List<double>? frame;
        if (flags & 6 != 0) {
          frame = [
            for (var i = 0; i < 4; i++) data.i16(pos + 2 * i).toDouble(),
          ];
          pos += 8;
        }
        final text = letters(data.part(pos, count));
        pos += count + (count & 1);
        _framed(flags, frame, () {
          write(text, x, y, [
            if (pos + 2 * count <= data.length)
              for (var i = 0; i < count; i++) data.i16(pos + 2 * i),
          ]);
        });
      case 0x061D:
        final (width, height) = _pair(data, 10);
        final (x, y) = _pair(data, 14);
        copy(null, x, y, width, height, data.u32(6));
      case 0x0940 when data.length > 24:
        final (width, height) = _pair(data, 14);
        final (x, y) = _pair(data, 18);
        final (fromX, fromY) = _pair(data, 10);
        copy(
          OfficeDib.decode(
            data.part(22, data.length - 22),
          )?.part(fromX.toInt(), fromY.toInt(), width.toInt(), height.toInt()),
          x,
          y,
          width,
          height,
          data.u32(6),
        );
      case 0x0940:
        final (width, height) = _pair(data, 16);
        final (x, y) = _pair(data, 20);
        copy(null, x, y, width, height, data.u32(6));
      case 0x0B41 || 0x0F43:
        final start = type == 0x0B41 ? 10 : 12;
        final (fromWidth, fromHeight) = _pair(data, start);
        final (fromX, fromY) = _pair(data, start + 4);
        final (width, height) = _pair(data, start + 8);
        final (x, y) = _pair(data, start + 12);
        final picture = data.length > start + 26
            ? OfficeDib.decode(data.part(start + 16, data.length - start - 16))
            : null;
        copy(
          picture?.part(
            fromX.toInt(),
            type == 0x0B41
                ? fromY.toInt()
                : picture.height - fromY.toInt() - fromHeight.toInt(),
            fromWidth.toInt(),
            fromHeight.toInt(),
          ),
          x,
          y,
          width,
          height,
          data.u32(6),
        );
    }
  }
}

class _EmfPlayer extends _Player {
  _EmfPlayer(super.bytes);

  final _objects = <int, Object>{};
  var _perMm = (x: 3.78, y: 3.78);

  @override
  List<double> get matrix {
    final (sx, sy) = switch (state.mapMode) {
      2 => (_perMm.x / 10, -_perMm.y / 10),
      3 => (_perMm.x / 100, -_perMm.y / 100),
      4 => (_perMm.x * .254, -_perMm.y * .254),
      5 => (_perMm.x * .0254, -_perMm.y * .0254),
      6 => (_perMm.x * 25.4 / 1440, -_perMm.y * 25.4 / 1440),
      7 || 8 => (
        state.viewWidth / state.windowWidth,
        state.viewHeight / state.windowHeight,
      ),
      _ => (1.0, 1.0),
    };
    final w = state.world;
    return [
      sx * w[0],
      sy * w[1],
      sx * w[2],
      sy * w[3],
      sx * (w[4] - state.windowX) + state.viewX,
      sy * (w[5] - state.windowY) + state.viewY,
    ];
  }

  OfficeMetafile? play() {
    final (deviceX, deviceY) = (input.i32(72), input.i32(76));
    final (mmX, mmY) = (input.i32(80), input.i32(84));
    if (deviceX > 0 && deviceY > 0 && mmX > 0 && mmY > 0) {
      _perMm = (x: deviceX / mmX, y: deviceY / mmY);
    }
    var pos = input.u32(4);
    while (pos >= 8 && pos + 8 <= input.length) {
      final type = input.u32(pos);
      final size = input.u32(pos + 4);
      if (size < 8 || type == 14) break;
      final data = _Bytes(input.part(pos, math.min(size, input.length - pos)));
      _record(() => _play(type, data));
      pos += size;
    }
    math.Rectangle<double> box(int at, double x, double y, int more) =>
        math.Rectangle(
          input.i32(at) * x,
          input.i32(at + 4) * y,
          (input.i32(at + 8) - input.i32(at) + more) * x,
          (input.i32(at + 12) - input.i32(at + 4) + more) * y,
        );
    // The frame counts, unless the drawing is somewhere else.
    final bounds = box(8, 1, 1, 1);
    var frame = box(24, _perMm.x / 100, _perMm.y / 100, 0);
    if (frame.width <= 0 ||
        frame.height <= 0 ||
        !frame.intersects(bounds) && bounds.width > 0 && bounds.height > 0) {
      frame = bounds;
    }
    return finish(frame.left, frame.top, frame.width, frame.height);
  }

  (double, double) _pair(_Bytes data, int at) =>
      (data.i32(at).toDouble(), data.i32(at + 4).toDouble());

  static List<double> _times(List<double> a, List<double> b) => [
    a[0] * b[0] + a[1] * b[2],
    a[0] * b[1] + a[1] * b[3],
    a[2] * b[0] + a[3] * b[2],
    a[2] * b[1] + a[3] * b[3],
    a[4] * b[0] + a[5] * b[2] + b[4],
    a[4] * b[1] + a[5] * b[3] + b[5],
  ];

  OfficeDib? _picture(_Bytes data, int at, {bool alpha = false}) {
    final (info, infoSize) = (data.u32(at), data.u32(at + 4));
    final (bits, bitsSize) = (data.u32(at + 8), data.u32(at + 12));
    if (infoSize == 0 || bitsSize == 0) return null;
    return OfficeDib.decode(
      data.part(info, infoSize),
      bits: data.part(bits, math.min(bitsSize, data.length - bits)),
      alpha: alpha,
    );
  }

  void _play(int type, _Bytes data) {
    switch (type) {
      case >= 2 && <= 6 || >= 85 && <= 89:
        final wide = type < 85;
        final kind = wide ? type : type - 83;
        poly(
          read(data, 28, data.u32(24), wide: wide),
          closed: kind == 3,
          curves: kind == 2 || kind == 5,
          to: kind >= 5,
        );
      case 7 || 8 || 90 || 91:
        final count = data.u32(24);
        if (count * 4 > data.length) return;
        final counts = [for (var i = 0; i < count; i++) data.u32(32 + 4 * i)];
        final all = counts.fold(0, (sum, size) => sum + size);
        polys(
          counts,
          read(data, 32 + 4 * count, all, wide: type < 90),
          closed: type == 8 || type == 91,
        );
      case 9 || 11:
        final (width, height) = _pair(data, 8);
        if (width == 0 || height == 0) return;
        if (type == 9) {
          state
            ..windowWidth = width
            ..windowHeight = height;
        } else {
          state
            ..viewWidth = width
            ..viewHeight = height;
        }
      case 10:
        final (x, y) = _pair(data, 8);
        state
          ..windowX = x
          ..windowY = y;
      case 12:
        final (x, y) = _pair(data, 8);
        state
          ..viewX = x
          ..viewY = y;
      case 17:
        state.mapMode = data.u32(8);
      case 18:
        state.opaque = data.u32(8) == 2;
      case 19:
        state.evenOdd = data.u32(8) != 2;
      case 20:
        state.hidden = data.u32(8) == 11;
      case 22:
        state.textAlign = data.u32(8);
      case 24:
        state.textColor = data.u32(8);
      case 25:
        state.ground = data.u32(8);
      case 27:
        final (x, y) = _pair(data, 8);
        moveTo(x, y);
      case 54:
        final (x, y) = _pair(data, 8);
        lineTo(x, y);
      case 30:
        final (left, top) = _pair(data, 8);
        final (right, bottom) = _pair(data, 16);
        clipBox(left, top, right, bottom);
      case 31 || 32:
        final [upX, downX, upY, downY] = [
          for (var i = 0; i < 4; i++) data.i32(8 + 4 * i),
        ];
        if (upX == 0 || upY == 0 || downX == 0 || downY == 0) return;
        if (type == 31) {
          state
            ..viewWidth *= upX / downX
            ..viewHeight *= upY / downY;
        } else {
          state
            ..windowWidth *= upX / downX
            ..windowHeight *= upY / downY;
        }
      case 33:
        save();
      case 34:
        restore(data.i32(8));
      case 35 || 36:
        final other = [for (var i = 0; i < 6; i++) data.f32(8 + 4 * i)];
        final mode = type == 35 ? 4 : data.u32(32);
        state.world = switch (mode) {
          1 => const [1, 0, 0, 1, 0, 0],
          2 => _times(other, state.world),
          3 => _times(state.world, other),
          _ => other,
        };
      case 37:
        final id = data.u32(8);
        use(id < 0x80000000 ? _objects[id] : _stock[id & 0xFFFF]);
      case 38:
        _objects[data.u32(8)] = _Player.penOf(
          data.u32(12),
          data.i32(16).toDouble(),
          color(data.u32(24)),
        );
      case 39:
        _objects[data.u32(8)] = brushOf(data.u32(12), data.u32(16));
      case 40:
        _objects.remove(data.u32(8));
      case 42 || 43 || 44:
        final (left, top) = _pair(data, 8);
        final (right, bottom) = _pair(data, 16);
        if (type == 42) {
          ellipse(left, top, right, bottom);
        } else {
          final (roundX, roundY) = type == 44 ? _pair(data, 24) : (0.0, 0.0);
          box(left, top, right, bottom, roundX: roundX / 2, roundY: roundY / 2);
        }
      case 45 || 46 || 47 || 55:
        arc(
          [for (var i = 0; i < 4; i++) data.i32(8 + 4 * i).toDouble()],
          [for (var i = 0; i < 4; i++) data.i32(24 + 4 * i).toDouble()],
          chord: type == 46,
          pie: type == 47,
          to: type == 55,
        );
      case 57:
        state.clockwise = data.u32(8) == 2;
      case 48:
        if (_objects[data.u32(8)] case final _Palette palette) {
          state.palette = palette;
        }
      case 49:
        _objects[data.u32(8)] = _Player.paletteOf(data, 16, data.u16(14));
      case 59:
        outline = [];
        recording = true;
      case 60:
        recording = false;
      case 61:
        if (recording && outline!.isNotEmpty) outline!.add(_Player._close);
      case 62 || 63 || 64:
        final steps = outline;
        outline = null;
        recording = false;
        if (steps != null) draw(steps, fill: type < 64, stroke: type > 62);
      case 68:
        outline = null;
        recording = false;
      case 67:
        final steps = outline;
        outline = null;
        recording = false;
        if (steps == null || steps.isEmpty) return;
        if (data.u32(8) == 5) state.clips = const [];
        clipTo(MetafileClip(steps, evenOdd: state.evenOdd));
      case 75:
        _region(data);
      case 76 || 77 || 114 || 116:
        final (x, y) = _pair(data, 24);
        final (width, height) = _pair(data, 32);
        final blend = type == 114 ? data.u32(40) : 0;
        var picture = _picture(data, 84, alpha: blend >> 24 & 1 == 1);
        if (picture != null) {
          final (fromX, fromY) = (data.i32(44), data.i32(48));
          final (fromWidth, fromHeight) = type == 76
              ? (width.toInt(), height.toInt())
              : (data.i32(100), data.i32(104));
          picture = picture.part(fromX, fromY, fromWidth, fromHeight);
          if (type == 114) picture = picture.faded(blend >> 16 & 0xFF);
          if (type == 116) picture = picture.without(data.u32(40));
        }
        copy(
          picture,
          x,
          y,
          width,
          height,
          type < 100 ? data.u32(40) : 0x00CC0020,
        );
      case 80 || 81:
        final (x, y) = _pair(data, 24);
        final picture = _picture(data, 48);
        if (picture == null) return;
        final (fromX, fromY) = (data.i32(32), data.i32(36));
        final (fromWidth, fromHeight) = (data.i32(40), data.i32(44));
        final m = matrix;
        final (width, height) = type == 81
            ? _pair(data, 72)
            : (
                fromWidth / (m[0] == 0 ? 1 : m[0].abs()),
                fromHeight / (m[3] == 0 ? 1 : m[3].abs()),
              );
        copy(
          picture.part(
            fromX,
            picture.height - fromY - fromHeight,
            fromWidth,
            fromHeight,
          ),
          x,
          y,
          width,
          height,
          type == 81 ? data.u32(68) : 0x00CC0020,
        );
      case 82:
        _objects[data.u32(8)] = _Player.fontOf(data, 12, wide: true);
      case 83 || 84:
        _text(data, wide: type == 84);
      case 93 || 94:
        final (info, infoSize) = (data.u32(16), data.u32(20));
        final (bits, bitsSize) = (data.u32(24), data.u32(28));
        _objects[data.u32(8)] = _Brush(
          OfficeDib.decode(
            data.part(info, infoSize),
            bits: data.part(bits, bitsSize),
          )?.mean,
        );
      case 95:
        final style = data.u32(28);
        // Lines that are not geometric are as thin as the device can.
        final width = style & 0xF0000 == 0 ? 0 : data.u32(32);
        final pen = _Player.penOf(style, width.toDouble(), color(data.u32(40)));
        _objects[data.u32(8)] = _Pen(
          pen.color,
          pen.width,
          none: pen.none || data.u32(36) == 1,
          dashes: pen.dashes,
          round: style & 0xF00 == 0 && style & 0xF000 == 0,
        );
      case 118:
        _gradient(data);
    }
  }

  void _region(_Bytes data) {
    final size = data.u32(8);
    final mode = data.u32(12);
    if (mode != 1 && mode != 5) return;
    if (mode == 5) state.clips = const [];
    if (size < 32) return;
    final count = data.u32(24);
    if (count > 10000) return;
    if (count == 0) {
      state.clips = null;
      return;
    }
    // The rectangles are in the space of the device.
    math.Rectangle<double> one(int i) => math.Rectangle.fromPoints(
      math.Point(
        data.i32(48 + 16 * i).toDouble(),
        data.i32(52 + 16 * i).toDouble(),
      ),
      math.Point(
        data.i32(56 + 16 * i).toDouble(),
        data.i32(60 + 16 * i).toDouble(),
      ),
    );
    clipTo(
      count == 1
          ? _Player._clipOf(one(0))
          : MetafileClip([
              for (var i = 0; i < count; i++) ..._Player._clipOf(one(i)).steps,
            ]),
    );
  }

  void _text(_Bytes data, {required bool wide}) {
    final (x, y) = _pair(data, 36);
    final count = data.u32(44);
    final start = data.u32(48);
    final flags = data.u32(52);
    final widths = data.u32(72);
    if (count > 65536) return;
    final frame = [for (var i = 0; i < 4; i++) data.i32(56 + 4 * i).toDouble()];
    _framed(flags, flags & 0x100 != 0 ? null : frame, () {
      // Numbers of glyphs say nothing without the font of the file.
      if (count == 0 || flags & 0x10 != 0) return;
      final text = wide
          ? String.fromCharCodes([
              for (var i = 0; i < count; i++) data.u16(start + 2 * i),
            ])
          : letters(data.part(start, count));
      write(text, x, y, [
        if (widths >= 76 && widths + 4 * count <= data.length)
          for (var i = 0; i < count; i++) data.i32(widths + 4 * i),
      ]);
    });
  }

  void _gradient(_Bytes data) {
    final clips = state.clips;
    if (clips == null || state.hidden) return;
    final corners = data.u32(24);
    final shapes = data.u32(28);
    final mode = data.u32(32);
    if (corners > 4096 || shapes > 4096) return;
    ({double x, double y, List<double> color}) corner(int index) {
      if (index >= corners) throw const FormatException('No such corner.');
      final start = 36 + 16 * index;
      return (
        x: data.i32(start).toDouble(),
        y: data.i32(start + 4).toDouble(),
        color: [for (var i = 0; i < 3; i++) data.u16(start + 8 + 2 * i) / 256],
      );
    }

    String mixed(List<double> parts) => parts
        .map(
          (part) =>
              part.round().clamp(0, 255).toRadixString(16).padLeft(2, '0'),
        )
        .join()
        .toUpperCase();
    final start = 36 + 16 * corners;
    for (var shape = 0; shape < shapes; shape++) {
      if (mode == 2) {
        final all = [
          for (var i = 0; i < 3; i++)
            corner(data.u32(start + 12 * shape + 4 * i)),
        ];
        add(
          MetafileShape(
            [
              for (final (i, one) in all.indexed)
                step(i == 0 ? 'M' : 'L', [one.x, one.y]),
              _Player._close,
            ],
            clips,
            fill: mixed([
              for (var i = 0; i < 3; i++)
                all.fold(0.0, (sum, one) => sum + one.color[i]) / 3,
            ]),
          ),
        );
        continue;
      }
      final a = corner(data.u32(start + 8 * shape));
      final b = corner(data.u32(start + 8 * shape + 4));
      const strips = 48;
      for (var i = 0; i < strips; i++) {
        final (from, to) = (i / strips, 1.0);
        // Each strip goes on below the next, so that no gap is seen.
        final color = mixed([
          for (var part = 0; part < 3; part++)
            a.color[part] + (b.color[part] - a.color[part]) * (i + .5) / strips,
        ]);
        paint(
          mode == 0
              ? place(
                  a.x + (b.x - a.x) * from,
                  a.y,
                  a.x + (b.x - a.x) * to,
                  b.y,
                )
              : place(
                  a.x,
                  a.y + (b.y - a.y) * from,
                  b.x,
                  a.y + (b.y - a.y) * to,
                ),
          color,
        );
      }
    }
  }

  static const _stock = <int, Object>{
    0: _Brush('FFFFFF'),
    1: _Brush('C0C0C0'),
    2: _Brush('808080'),
    3: _Brush('404040'),
    4: _Brush('000000'),
    5: _Brush(null),
    6: _Pen('FFFFFF', 0),
    7: _Pen('000000', 0),
    8: _Pen('000000', 0, none: true),
    18: _Brush('FFFFFF'),
    19: _Pen('000000', 0),
  };
}

extension on _Player {
  /// Writes in a [frame] that is filled or that cuts the letters, if [flags]
  /// say so.
  void _framed(int flags, List<double>? frame, void Function() write) {
    if (frame == null || flags & 6 == 0) return write();
    final [left, top, right, bottom] = frame;
    if (flags & 2 != 0) {
      paint(place(left, top, right, bottom), color(state.ground));
    }
    final (clips, opaque) = (state.clips, state.opaque);
    if (flags & 4 != 0) clipBox(left, top, right, bottom);
    if (flags & 2 != 0) state.opaque = false;
    write();
    state
      ..clips = clips
      ..opaque = opaque;
  }
}
