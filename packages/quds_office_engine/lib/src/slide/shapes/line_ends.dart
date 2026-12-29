import 'dart:math' as math;

import '../model/pml_presentation.dart';

/// A line with arrows or other marks at its ends, ready to be drawn.
typedef PmlEndedLine = ({
  List<(double, double)> line,
  List<List<(double, double)>> ends,
});

/// The line of [shape] within a box, or null if its ends are plain or it is no
/// line. All of [PmlEndedLine.ends] are areas in the color of the line.
PmlEndedLine? endedLine(
  PmlShape shape,
  double left,
  double top,
  double width,
  double height, {
  PmlTransform? transform,
}) {
  if (shape.lineStart == PmlLineEnd.none && shape.lineEnd == PmlLineEnd.none) {
    return null;
  }
  final line = <(double, double)>[];
  switch (shape.preset) {
    case PmlShapePreset.connector:
      final geometry = transform ?? shape.transform;
      final (flipH, flipV) = (geometry.flipH, geometry.flipV);
      line
        ..add((flipH ? left + width : left, flipV ? top + height : top))
        ..add((flipH ? left : left + width, flipV ? top : top + height));
    case PmlShapePreset.freeform:
      final (w, h) = (shape.pathWidth, shape.pathHeight);
      if (w == null || h == null) return null;
      for (final (index, point) in shape.path.indexed) {
        // Only one line that is open has ends.
        if (point.close || point.move && index > 0) return null;
        line.add((
          left + (w > 0 ? point.x * width / w : point.x / 12700),
          top + (h > 0 ? point.y * height / h : point.y / 12700),
        ));
      }
    default:
      return null;
  }
  if (line.length < 2) return null;
  // Marks do not get smaller than those of a line of two points.
  final size = 3 * math.max(2.0, shape.strokeWidth);
  final ends = <List<(double, double)>>[];
  void end(PmlLineEnd kind) {
    if (kind == PmlLineEnd.none) return;
    final tip = line.last;
    // The direction is that of the last piece with a length to speak of.
    var from = tip;
    var reach = 0.0;
    for (final point in line.reversed.skip(1)) {
      from = point;
      reach = math.sqrt(
        math.pow(tip.$1 - from.$1, 2) + math.pow(tip.$2 - from.$2, 2),
      );
      if (reach >= size / 2) break;
    }
    if (reach == 0) return;
    final (dx, dy) = ((tip.$1 - from.$1) / reach, (tip.$2 - from.$2) / reach);
    (double, double) at(double back, double aside) => (
      tip.$1 - (dx * back + dy * aside) * size,
      tip.$2 - (dy * back - dx * aside) * size,
    );
    ends.add(switch (kind) {
      PmlLineEnd.diamond => [at(-0.5, 0), at(0, 0.5), at(0.5, 0), at(0, -0.5)],
      PmlLineEnd.oval => [
        for (var i = 0; i < 24; i++)
          at(
            0.5 * math.cos(i * math.pi / 12),
            0.5 * math.sin(i * math.pi / 12),
          ),
      ],
      PmlLineEnd.stealth => [at(0, 0), at(1, 0.5), at(0.65, 0), at(1, -0.5)],
      PmlLineEnd.arrow => [
        at(0, 0),
        at(1, 0.6),
        at(1, 0.35),
        at(0.45, 0.1),
        at(0.45, -0.1),
        at(1, -0.35),
        at(1, -0.6),
      ],
      _ => [at(0, 0), at(1, 0.5), at(1, -0.5)],
    });
    if (kind == PmlLineEnd.diamond || kind == PmlLineEnd.oval) return;
    // The line itself stops within the mark, whose tip stays sharp.
    while (line.length > 2 && reach < size / 2) {
      line.removeLast();
      final (x, y) = line[line.length - 1];
      reach = math.sqrt(math.pow(tip.$1 - x, 2) + math.pow(tip.$2 - y, 2));
    }
    line.last = at(math.min(0.5, reach / size), 0);
  }

  end(shape.lineEnd);
  if (shape.lineStart != PmlLineEnd.none) {
    final turned = line.reversed.toList();
    line
      ..clear()
      ..addAll(turned);
    end(shape.lineStart);
  }
  return (line: line, ends: ends);
}
