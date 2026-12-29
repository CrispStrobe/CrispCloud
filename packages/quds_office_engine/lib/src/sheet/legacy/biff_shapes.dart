import 'dart:math' as math;
import 'dart:typed_data';

import '../../visual/office_visual.dart';
import '../serial/shape_anchor.dart';
import '../shared_strings.dart';
import 'biff_formula.dart';

/// How letters of a text look.
typedef BiffTextFont = ({
  String family,
  double size,
  bool bold,
  bool italic,
  bool strike,
  String underline,
  String rgb,
  SmlRunVerticalPosition position,
});

/// What the records of an object tell about it, besides its drawing.
class BiffObject {
  BiffObject(Uint8List data) {
    final bytes = BiffBytes(data);
    if (bytes.remaining < 10) return;
    bytes.take(4);
    kind = bytes.u16();
    bytes.take(2);
    prints = bytes.u16() & 0x10 != 0;
  }

  int kind = -1;
  bool prints = true;

  /// The numbers for the sides that its text is at, and for how it is turned.
  int horizontal = 1;
  int vertical = 1;
  int turned = 0;
  List<SmlRichStringPart> text = const [];

  /// Whether it is a shape, and no comment, button or list of a filter.
  bool get isShape =>
      const {0x01, 0x02, 0x03, 0x04, 0x06, 0x09, 0x1E}.contains(kind);

  /// Reads the text from its record and those that continue it.
  void readText(
    Uint8List data,
    List<Uint8List> more,
    BiffTextFont? Function(int number) font,
  ) {
    final bytes = BiffBytes(data);
    if (bytes.remaining < 14) return;
    final flags = bytes.u16();
    horizontal = flags >> 1 & 7;
    vertical = flags >> 4 & 7;
    turned = bytes.u16();
    bytes.take(6);
    var left = bytes.u16();
    final runs = bytes.u16();
    final letters = StringBuffer();
    var next = 0;
    for (; next < more.length && left > 0; next++) {
      final part = BiffBytes(more[next]);
      if (part.remaining == 0) return;
      final wide = part.data.first & 1 != 0;
      final count = math.min((part.remaining - 1) ~/ (wide ? 2 : 1), left);
      letters.write(part.text(count));
      left -= count;
    }
    final whole = letters.toString();
    final starts = <(int, int)>[];
    if (next < more.length && runs >= 8) {
      final part = BiffBytes(more[next]);
      for (var i = 0; i < runs ~/ 8 && part.remaining >= 8; i++) {
        starts.add((part.u16(), part.u16()));
        part.take(4);
      }
    }
    if (starts.isEmpty || starts.first.$1 > 0) starts.insert(0, (0, -1));
    text = [
      for (final (index, (start, number)) in starts.indexed)
        if (math.min(
              index + 1 < starts.length ? starts[index + 1].$1 : whole.length,
              whole.length,
            )
            case final end when end > start)
          (
            text: whole.substring(start, end),
            font: number < 0 ? null : font(number),
          ),
    ];
  }
}

/// Says in the words of newer files what a shape of a BIFF8 file looks like.
class BiffShape {
  BiffShape({
    required this.kind,
    required this.flags,
    required this.numbers,
    required this.arrays,
    required this.name,
    required this.description,
    required this.object,
    required this.color,
  });

  /// Its kind and its flags in the file.
  final int kind;
  final int flags;

  /// Its properties by their number.
  final Map<int, int> numbers;
  final Map<int, Uint8List> arrays;
  final String name;
  final String description;
  final BiffObject object;
  final String? Function(int index) color;

  static const _names = {
    1: 'rect',
    2: 'roundRect',
    3: 'ellipse',
    4: 'diamond',
    5: 'triangle',
    6: 'rtTriangle',
    7: 'parallelogram',
    8: 'trapezoid',
    9: 'hexagon',
    10: 'octagon',
    11: 'plus',
    12: 'star5',
    13: 'rightArrow',
    14: 'rightArrow',
    15: 'homePlate',
    16: 'cube',
    17: 'wedgeRoundRectCallout',
    18: 'star16',
    19: 'arc',
    20: 'line',
    21: 'plaque',
    22: 'can',
    23: 'donut',
    32: 'straightConnector1',
    33: 'bentConnector2',
    34: 'bentConnector3',
    35: 'bentConnector4',
    36: 'bentConnector5',
    37: 'curvedConnector2',
    38: 'curvedConnector3',
    39: 'curvedConnector4',
    40: 'curvedConnector5',
    41: 'callout1',
    42: 'callout2',
    43: 'callout3',
    44: 'accentCallout1',
    45: 'accentCallout2',
    46: 'accentCallout3',
    47: 'borderCallout1',
    48: 'borderCallout2',
    49: 'borderCallout3',
    50: 'accentBorderCallout1',
    51: 'accentBorderCallout2',
    52: 'accentBorderCallout3',
    53: 'ribbon',
    54: 'ribbon2',
    55: 'chevron',
    56: 'pentagon',
    57: 'noSmoking',
    58: 'star8',
    59: 'star16',
    60: 'star32',
    61: 'wedgeRectCallout',
    62: 'wedgeRoundRectCallout',
    63: 'wedgeEllipseCallout',
    64: 'wave',
    65: 'foldedCorner',
    66: 'leftArrow',
    67: 'downArrow',
    68: 'upArrow',
    69: 'leftRightArrow',
    70: 'upDownArrow',
    71: 'irregularSeal1',
    72: 'irregularSeal2',
    73: 'lightningBolt',
    74: 'heart',
    76: 'quadArrow',
    77: 'leftArrowCallout',
    78: 'rightArrowCallout',
    79: 'upArrowCallout',
    80: 'downArrowCallout',
    81: 'leftRightArrowCallout',
    82: 'upDownArrowCallout',
    83: 'quadArrowCallout',
    84: 'bevel',
    85: 'leftBracket',
    86: 'rightBracket',
    87: 'leftBrace',
    88: 'rightBrace',
    89: 'leftUpArrow',
    90: 'bentUpArrow',
    91: 'bentArrow',
    92: 'star24',
    93: 'stripedRightArrow',
    94: 'notchedRightArrow',
    95: 'blockArc',
    96: 'smileyFace',
    97: 'verticalScroll',
    98: 'horizontalScroll',
    99: 'circularArrow',
    100: 'circularArrow',
    101: 'uturnArrow',
    102: 'curvedRightArrow',
    103: 'curvedLeftArrow',
    104: 'curvedUpArrow',
    105: 'curvedDownArrow',
    106: 'cloudCallout',
    107: 'ellipseRibbon',
    108: 'ellipseRibbon2',
    109: 'flowChartProcess',
    110: 'flowChartDecision',
    111: 'flowChartInputOutput',
    112: 'flowChartPredefinedProcess',
    113: 'flowChartInternalStorage',
    114: 'flowChartDocument',
    115: 'flowChartMultidocument',
    116: 'flowChartTerminator',
    117: 'flowChartPreparation',
    118: 'flowChartManualInput',
    119: 'flowChartManualOperation',
    120: 'flowChartConnector',
    121: 'flowChartPunchedCard',
    122: 'flowChartPunchedTape',
    123: 'flowChartSummingJunction',
    124: 'flowChartOr',
    125: 'flowChartCollate',
    126: 'flowChartSort',
    127: 'flowChartExtract',
    128: 'flowChartMerge',
    129: 'flowChartOfflineStorage',
    130: 'flowChartOnlineStorage',
    131: 'flowChartMagneticTape',
    132: 'flowChartMagneticDisk',
    133: 'flowChartMagneticDrum',
    134: 'flowChartDisplay',
    135: 'flowChartDelay',
    176: 'flowChartAlternateProcess',
    177: 'flowChartOffpageConnector',
    182: 'leftRightUpArrow',
    183: 'sun',
    184: 'moon',
    185: 'bracketPair',
    186: 'bracePair',
    187: 'star4',
    188: 'doubleWave',
    202: 'rect',
  };

  /// The anchor from [start] to [end], for a place of [width] and [height]
  /// pixels, or null if there is nothing to be seen.
  String? anchor(
    int id,
    SmlDrawingMarker start,
    SmlDrawingMarker end,
    double width,
    double height, {
    String? moves,
  }) {
    final broken = _hasBrokenFormulas;
    final path = _names[kind] == null && !broken ? _path(width, height) : null;
    // A box is better than nothing where there is something in it.
    final own =
        _names[kind] ??
        (broken && (object.text.isNotEmpty || _on(0x01BF, 0x10))
            ? 'rect'
            : null);
    if (!object.isShape ||
        kind == 201 ||
        (numbers[0x03BF] ?? 0) & 0x20002 == 0x20002 ||
        own == null && path == null) {
      return null;
    }
    final line = kind == 20 || kind >= 32 && kind <= 40;
    final connector = flags & 0x100 != 0 && line;
    return ShapeAnchor.write(
      id: id,
      name: name,
      description: description,
      start: start,
      end: end,
      width: width,
      height: height,
      moves: moves,
      prints: object.prints,
      textBox: kind == 202,
      connector: connector,
      degrees: (numbers[0x0004] ?? 0).toSigned(32) / 65536,
      flipH: flags & 0x40 != 0,
      // Newer files have a trapezoid with the short side on top.
      flipV: (flags & 0x80 != 0) != (kind == 8),
      look: (a, width, height) {
        if (own != null) {
          ShapeAnchor.preset(a, own, _guides(own, width, height));
        } else {
          ShapeAnchor.outline(a, path!);
        }
        if (!line) _writeFill(a);
        _writeLine(a);
      },
      body: {
        if (object.turned == 2) 'vert': 'vert270',
        if (object.turned == 3) 'vert': 'vert',
        'wrap': numbers[0x0085] == 2 ? 'none' : 'square',
        for (final (name, property) in const [
          ('lIns', 0x0081),
          ('tIns', 0x0082),
          ('rIns', 0x0083),
          ('bIns', 0x0084),
        ])
          if (numbers[property] case final inset?)
            name: '${inset.toSigned(32)}',
        'anchor': switch (object.vertical) {
          2 => 'ctr',
          3 => 'b',
          _ => 't',
        },
      },
      text: object.text.isEmpty ? const [] : _paragraphs(),
    );
  }

  /// The numbers for corners and tips, which count to 21600 in old files.
  Map<String, int> _guides(String name, double width, double height) {
    int? adjust(int index) => numbers[0x0147 + index]?.toSigned(32);
    int share(num part) => (part * 100000 / 21600).round();
    final (first, second) = (adjust(0), adjust(1));
    final side = math.min(width, height);
    if (side <= 0) return const {};
    switch (name) {
      case 'wedgeRectCallout' ||
          'wedgeRoundRectCallout' ||
          'wedgeEllipseCallout' ||
          'cloudCallout':
        return {
          'adj1': share((first ?? 1350) - 10800),
          'adj2': share((second ?? 25920) - 10800),
          if (name == 'wedgeRoundRectCallout') 'adj3': 16667,
        };
      case 'roundRect' || 'plus' || 'octagon' || 'triangle' || 'bracketPair':
        return {if (first != null) 'adj': share(first)};
      case 'bentConnector3' || 'curvedConnector3':
        return {if (first != null) 'adj1': share(first)};
      case 'leftBrace' || 'rightBrace':
        return {
          if (first != null) 'adj1': share(first * height / side),
          if (second != null) 'adj2': share(second),
        };
      case 'rightArrow' || 'downArrow' || 'leftArrow' || 'upArrow':
        final back = name == 'leftArrow' || name == 'upArrow';
        final long = name == 'rightArrow' || name == 'leftArrow'
            ? width
            : height;
        return {
          if (second != null) 'adj1': share(21600 - 2 * second),
          if (first != null)
            'adj2': share((back ? first : 21600 - first) * long / side),
        };
      case 'leftRightArrow':
        return {
          if (second != null) 'adj1': share(21600 - 2 * second),
          if (first != null) 'adj2': share(first * width / side),
        };
      case 'upDownArrow':
        return {
          if (first != null) 'adj1': share(21600 - 2 * first),
          if (second != null) 'adj2': share(second * height / side),
        };
      default:
        return const {};
    }
  }

  String? _color(int? value, {String? otherwise}) {
    if (value == null) return otherwise;
    final low = value & 0xFF;
    switch (value >>> 24 & 0xFF) {
      case final kind when kind & 0x08 != 0:
        return switch (low) {
          0x40 || 0x4D || 0x4F || 0x51 => '000000',
          0x41 || 0x4E => 'FFFFFF',
          0x50 => 'FFFFE1',
          _ => color(low) ?? otherwise,
        };
      case final kind when kind & 0x10 != 0:
        return otherwise;
      default:
        String hex(int part) => part.toRadixString(16).padLeft(2, '0');
        return '${hex(low)}${hex(value >> 8 & 0xFF)}${hex(value >> 16 & 0xFF)}'
            .toUpperCase();
    }
  }

  bool _on(int property, int bit) {
    final value = numbers[property] ?? 0;
    return value & bit << 16 == 0 || value & bit != 0;
  }

  void _writeFill(DrawingElement a) {
    if (!_on(0x01BF, 0x10)) {
      a('noFill');
      return;
    }
    final front = _color(numbers[0x0181], otherwise: 'FFFFFF')!;
    final back = _color(numbers[0x0183], otherwise: 'FFFFFF')!;
    final opacity = numbers[0x0182];
    void paint(String color) => a('srgbClr', {'val': color}, () {
      if (opacity != null && opacity >= 0 && opacity < 65536) {
        a('alpha', {'val': '${(opacity * 100000 / 65536).round()}'});
      }
    });
    final kind = numbers[0x0180] ?? 0;
    if (kind < 4 || kind > 8) {
      a('solidFill', null, () => paint(front));
      return;
    }
    final focus = (numbers[0x018C] ?? 0).toSigned(32);
    final stops = switch (focus) {
      0 => [(0, back), (100000, front)],
      100 || -100 => [(0, front), (100000, back)],
      < 0 => [(0, front), (-focus * 1000, back), (100000, front)],
      _ => [(0, back), (focus * 1000, front), (100000, back)],
    };
    a('gradFill', {'rotWithShape': '1'}, () {
      a('gsLst', null, () {
        for (final (place, color) in stops) {
          a('gs', {'pos': '${place.clamp(0, 100000)}'}, () => paint(color));
        }
      });
      final angle = (numbers[0x018B] ?? 0).toSigned(32) / 65536;
      a('lin', {
        'ang': '${((90 - angle) % 360 * 60000).round()}',
        'scaled': '1',
      });
    });
  }

  void _writeLine(DrawingElement a) {
    a('ln', {'w': '${(numbers[0x01CB] ?? 9525).clamp(0, 20116800)}'}, () {
      if (!_on(0x01FF, 0x08)) {
        a('noFill');
        return;
      }
      a('solidFill', null, () {
        a('srgbClr', {'val': _color(numbers[0x01C0], otherwise: '000000')!});
      });
      final dash = const [
        null,
        'sysDash',
        'sysDot',
        'sysDashDot',
        'sysDashDotDot',
        'dot',
        'dash',
        'lgDash',
        'dashDot',
        'lgDashDot',
        'lgDashDotDot',
      ].elementAtOrNull(numbers[0x01CE] ?? 0);
      if (dash != null) a('prstDash', {'val': dash});
      for (final (name, property) in [
        ('headEnd', 0x01D0),
        ('tailEnd', 0x01D1),
      ]) {
        final end = const {
          1: 'triangle',
          2: 'stealth',
          3: 'diamond',
          4: 'oval',
          5: 'arrow',
        }[numbers[property]];
        if (end != null) a(name, {'type': end});
      }
    });
  }

  List<ShapeParagraph> _paragraphs() {
    final paragraphs = <List<SmlRichStringPart>>[[]];
    for (final part in object.text) {
      for (final (index, line) in part.text.split('\n').indexed) {
        if (index > 0) paragraphs.add([]);
        if (line.isNotEmpty) {
          paragraphs.last.add((text: line, font: part.font));
        }
      }
    }
    return [
      for (final parts in paragraphs)
        (
          align: switch (object.horizontal) {
            2 => 'ctr',
            3 => 'r',
            4 => 'just',
            _ => 'l',
          },
          rightToLeft: numbers[0x008B] == 1,
          parts: parts,
        ),
    ];
  }

  // An outline of its own.

  static List<Uint8List> _items(Uint8List? data) {
    if (data == null || data.length < 6) return const [];
    final bytes = BiffBytes(data);
    final count = bytes.u16();
    bytes.u16();
    final size = switch (bytes.u16()) {
      0xFFF0 => 4,
      final size => size,
    };
    if (size <= 0 || size > 64) return const [];
    return [
      for (var i = 0; i < count && bytes.remaining >= size; i++)
        bytes.take(size),
    ];
  }

  /// The points of all curves are ready to be written: `M`, `L`, `C` or `Z`.
  ShapeOutline? _path(double width, double height) {
    int number(int property) => (numbers[property] ?? 0).toSigned(32);
    final (left, top) = (number(0x0140), number(0x0141));
    var right = numbers[0x0142]?.toSigned(32) ?? 21600;
    var bottom = numbers[0x0143]?.toSigned(32) ?? 21600;
    if (right <= left || bottom <= top) {
      // Some programs count in hundredths of a millimeter then.
      right = left + (width * 2540 / 96).round();
      bottom = top + (height * 2540 / 96).round();
    }
    if (right <= left && bottom <= top) return null;
    final values = _values(left, top, right, bottom);
    double value(int number, {bool short = false}) => number < 0 && !short
        ? values.elementAtOrNull(number + 0x80000000) ?? 0
        : number.toDouble();
    final points = <(double, double)>[
      for (final item in _items(arrays[0x0145]))
        if (item.length >= 8)
          (
            value(ByteData.sublistView(item).getInt32(0, Endian.little)) - left,
            value(ByteData.sublistView(item).getInt32(4, Endian.little)) - top,
          )
        else if (item.length >= 4)
          (
            ByteData.sublistView(item).getInt16(0, Endian.little) - left + 0.0,
            ByteData.sublistView(item).getInt16(2, Endian.little) - top + 0.0,
          ),
    ];
    if (points.length < 2 || points.length > 20000) return null;
    final pen = ShapePen();
    var at = 0;
    List<(double, double)> take(int count) {
      final end = math.min(at + count, points.length);
      final taken = points.sublist(at, end);
      at = end;
      return taken.length == count ? taken : const [];
    }

    final segments = [
      for (final item in _items(arrays[0x0146]))
        if (item.length >= 2) item[0] | item[1] << 8,
    ];
    if (segments.isEmpty) {
      points.forEach(pen.line);
      if (points.isNotEmpty && points.first == points.last) pen.close();
    }
    for (final segment in segments) {
      final count = math.max(1, segment & 0x1FFF);
      switch (segment >> 13) {
        case 0:
          for (var i = 0; i < count && at < points.length; i++) {
            pen.line(take(1).single);
          }
        case 1:
          for (var i = 0; i < count && at < points.length; i++) {
            if (take(3) case [final one, final two, final to]) {
              pen.curve(one, two, to);
            }
          }
        case 2:
          if (take(1) case [final point]) pen.move(point);
        case 3:
          pen.close();
        case 5:
          final points = segment & 0xFF;
          switch (segment >> 8 & 0x1F) {
            case final kind when kind == 1 || kind == 2:
              for (var i = 0; i < points ~/ 3; i++) {
                if (take(3) case [final center, final radii, final turns]) {
                  const unit = math.pi / 180 / 65536;
                  pen.arc(
                    center,
                    radii.$1,
                    radii.$2,
                    (turns.$1 + left) * unit,
                    (turns.$2 + top) * unit,
                    joined: kind == 1,
                  );
                }
              }
            case final kind when kind >= 3 && kind <= 6:
              for (var i = 0; i < points ~/ 4; i++) {
                if (take(4) case [
                  final first,
                  final last,
                  final start,
                  final end,
                ]) {
                  pen.arcBetween(
                    first,
                    last,
                    start,
                    end,
                    clockwise: kind >= 5,
                    joined: kind.isOdd,
                  );
                }
              }
            case final kind when kind == 7 || kind == 8:
              // Quarters of ellipses that begin along one axis or the other.
              for (var i = 0; i < points; i++) {
                if (take(1) case [final to]) {
                  pen.quarter(to, flat: (kind == 7) == i.isEven);
                }
              }
          }
      }
    }
    pen.end();
    if (pen.parts.isEmpty) return null;
    return (
      width: (right - left).toDouble(),
      height: (bottom - top).toDouble(),
      parts: pen.parts,
    );
  }

  /// Whether numbers in the formulas did not fit. LibreOffice writes that for
  /// shapes from newer files, and does not draw them again, either.
  bool get _hasBrokenFormulas => _items(arrays[0x0156]).any((item) {
    if (item.length < 8) return false;
    final data = ByteData.sublistView(item);
    return [
      for (var at = 2; at < 8; at += 2) data.getInt16(at, Endian.little),
    ].contains(0x7FFF);
  });

  /// What the formulas for the points come to.
  List<double> _values(int left, int top, int right, int bottom) {
    final values = <double>[];
    for (final item in _items(arrays[0x0156])) {
      if (item.length < 8 || values.length >= 512) break;
      final data = ByteData.sublistView(item);
      final head = data.getUint16(0, Endian.little);
      double parameter(int index) {
        final number = data.getInt16(2 + index * 2, Endian.little);
        if (head & 0x2000 << index == 0) return number.toDouble();
        return switch (number) {
          0x0140 => (left + right) / 2,
          0x0141 => (top + bottom) / 2,
          0x0142 => (right - left).toDouble(),
          0x0143 => (bottom - top).toDouble(),
          >= 0x0147 && <= 0x014E =>
            (numbers[number] ?? 0).toSigned(32).toDouble(),
          >= 0x0400 => values.elementAtOrNull(number - 0x0400) ?? 0,
          _ => 0,
        };
      }

      final (x, y, z) = (parameter(0), parameter(1), parameter(2));
      // Angles are parts of a degree.
      double angle(double value) => value / 65536 * math.pi / 180;
      final result = switch (head & 0x1FFF) {
        0 => x + y - z,
        1 => z == 0 ? 0.0 : x * y / z,
        2 => (x + y) / 2,
        3 => x.abs(),
        4 => math.min(x, y),
        5 => math.max(x, y),
        6 => x > 0 ? y : z,
        7 => math.sqrt(x * x + y * y + z * z),
        8 => math.atan2(y, x) * 180 / math.pi * 65536,
        9 => x * math.sin(angle(y)),
        10 => x * math.cos(angle(y)),
        11 => x * math.cos(math.atan2(z, y)),
        12 => x * math.sin(math.atan2(z, y)),
        13 => math.sqrt(math.max(0, x)),
        14 => x + (y - z) * 65536,
        15 => y == 0 ? 0.0 : z * math.sqrt(math.max(0, 1 - x * x / (y * y))),
        16 => x * math.tan(angle(y)),
        _ => 0.0,
      };
      values.add(result.isFinite ? result : 0);
    }
    return values;
  }
}
