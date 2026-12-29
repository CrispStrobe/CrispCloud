import 'dart:math' as math;

import '../model/pml_presentation.dart';

/// The outlines of ready-made shapes that have no kind of their own in the
/// model, such as stars, braces, callouts and the parts of flowcharts.
abstract final class PresetPaths {
  /// The outline of [preset] with [width] and [height], or null if it is not
  /// known. The adjustments of the shape are [guides].
  static List<PmlPathPoint>? of(
    String preset,
    double width,
    double height, [
    Map<String, int> guides = const {},
  ]) {
    if (width < 0 || height < 0 || width == 0 && height == 0) return null;
    final path = _Path(width, height, guides);
    if (!_draw(path, preset)) return null;
    path.detail(-1);
    return path.points;
  }

  /// The outline of [shape] in units of a file for a place of [width] and
  /// [height] points, or null if its kind says it all: rectangles, ellipses and
  /// lines. Free ones have their own.
  static List<PmlPathPoint>? ofShape(
    PmlShape shape,
    double width,
    double height,
  ) {
    final (w, h) = (width * 12700, height * 12700);
    switch (shape.preset) {
      case PmlShapePreset.rect ||
          PmlShapePreset.ellipse ||
          PmlShapePreset.connector ||
          PmlShapePreset.freeform:
        return null;
      case PmlShapePreset.roundRect when shape.roundedCallout != null:
        final callout = shape.roundedCallout!;
        return of('wedgeRoundRectCallout', w, h, {
          'adj1': callout.tipX,
          'adj2': callout.tipY,
          'adj3': callout.corner,
        });
      case final preset:
        return of(preset.name, w, h, shape.guides);
    }
  }

  /// How far a straight piece goes in a round part, in degrees.
  static const _step = 10.0;

  static bool _draw(_Path p, String preset) {
    final (w, h) = (p.w, p.h);
    final (side, x, y) = (math.min(w, h), w / 2, h / 2);
    double part(String name, int value, [double most = 1]) =>
        ((p.guides[name] ?? value) / 100000).clamp(0.0, most);
    double free(String name, int value) =>
        ((p.guides[name] ?? value) / 100000).clamp(-100.0, 100.0);
    // A ratio of sides, for lengths along one that are parts of the other.
    double most(double length, [double share = 1]) =>
        side == 0 ? 0 : share * length / side;

    switch (preset) {
      case 'rect':
        p.polygon([(0, 0), (w, 0), (w, h), (0, h)]);
      case 'roundRect':
        final d = side * part('adj', 16667, 0.5);
        p.corners([d, d, d, d], round: 15);
      case 'ellipse':
        p.oval(x, y, x, y);
      case 'triangle':
        p.polygon([(w * part('adj', 50000), 0), (w, h), (0, h)]);
      case 'diamond':
        p.polygon([(x, 0), (w, y), (x, h), (0, y)]);
      case 'hexagon':
        final d = side * part('adj', 25000, most(w, 0.5));
        final high = y * free('vf', 115470) * math.sin(math.pi / 3);
        p.polygon([
          (0, y), (d, y - high), (w - d, y - high), //
          (w, y), (w - d, y + high), (d, y + high),
        ]);
      case 'pentagon':
        final (wide, high) = (free('hf', 105146), free('vf', 110557));
        p.polygon([
          for (var i = 0; i < 5; i++)
            (
              x + x * wide * math.sin(math.pi * 0.4 * i),
              y * high - y * high * math.cos(math.pi * 0.4 * i),
            ),
        ]);
      case 'homePlate' || 'chevron':
        final d = side * part('adj', 50000, most(w));
        p.polygon([
          (0, 0), (w - d, 0), (w, y), (w - d, h), (0, h), //
          if (preset == 'chevron') (d, y),
        ]);
      case 'parallelogram':
        final d = side * part('adj', 25000, most(w));
        p.polygon([(d, 0), (w, 0), (w - d, h), (0, h)]);
      case 'trapezoid':
        final d = side * part('adj', 25000, most(w, 0.5));
        p.polygon([(d, 0), (w - d, 0), (w, h), (0, h)]);
      case 'rightArrow' || 'leftArrow' || 'downArrow' || 'upArrow':
        final flat = preset == 'rightArrow' || preset == 'leftArrow';
        final back = preset == 'leftArrow' || preset == 'upArrow';
        final (long, wide) = flat ? (w, h) : (h, w);
        final half = wide * part('adj1', 50000) / 2;
        final neck = long - side * part('adj2', 50000, most(long));
        p.polygon([
          for (final (along, across) in [
            (0.0, wide / 2 - half), (neck, wide / 2 - half), (neck, 0.0), //
            (long, wide / 2), (neck, wide), (neck, wide / 2 + half),
            (0.0, wide / 2 + half),
          ])
            switch ((flat, back ? long - along : along)) {
              (true, final along) => (along, across),
              (false, final along) => (across, along),
            },
        ]);
      case 'rtTriangle':
        p.polygon([(0, h), (0, 0), (w, h)]);
      case 'octagon':
        final d = side * part('adj', 29289, 0.5);
        p.corners([d, d, d, d]);
      case 'snip1Rect':
        p.corners([0, side * part('adj', 16667, 0.5), 0, 0]);
      case 'snip2SameRect':
        final (top, bottom) = (
          side * part('adj1', 16667, 0.5),
          side * part('adj2', 0, 0.5),
        );
        p.corners([top, top, bottom, bottom]);
      case 'snip2DiagRect':
        final (one, two) = (
          side * part('adj1', 0, 0.5),
          side * part('adj2', 16667, 0.5),
        );
        p.corners([one, two, one, two]);
      case 'plus' || 'mathPlus':
        if (preset == 'mathPlus') {
          final d = side * part('adj1', 23520, 0.73490) / 2;
          final (l, t) = (w * 0.13255, h * 0.13255);
          p.polygon([
            (l, y - d), (x - d, y - d), (x - d, t), (x + d, t), //
            (x + d, y - d), (w - l, y - d), (w - l, y + d), (x + d, y + d), //
            (x + d, h - t), (x - d, h - t), (x - d, y + d), (l, y + d),
          ]);
          return true;
        }
        final d = side * part('adj', 25000, 0.5);
        p.polygon([
          (0, d), (d, d), (d, 0), (w - d, 0), (w - d, d), (w, d), //
          (w, h - d), (w - d, h - d), (w - d, h), (d, h), (d, h - d), //
          (0, h - d),
        ]);
      case 'mathMinus':
        final d = h * part('adj1', 23520) / 2;
        final l = w * 0.13255;
        p.polygon([(l, y - d), (w - l, y - d), (w - l, y + d), (l, y + d)]);
      case 'mathEqual':
        final (thick, gap) = (
          h * part('adj1', 23520, 0.36745),
          h * part('adj2', 11760) / 2,
        );
        final l = w * 0.13255;
        for (final top in [y - gap - thick, y + gap]) {
          p.polygon([
            (l, top), (w - l, top), (w - l, top + thick), (l, top + thick), //
          ]);
        }
      case 'star4':
        p.star(4, part('adj', 12500, 0.5));
      case 'star5':
        p.star(
          5,
          part('adj', 19098, 0.5),
          wide: free('hf', 105146),
          high: free('vf', 110557),
        );
      case 'star6':
        p.star(6, part('adj', 28868, 0.5), wide: free('hf', 115470));
      case 'star7':
        p.star(
          7,
          part('adj', 34601, 0.5),
          wide: free('hf', 102572),
          high: free('vf', 105210),
        );
      case 'star8':
        p.star(8, part('adj', 37500, 0.5));
      case 'star10':
        p.star(10, part('adj', 42533, 0.5), wide: free('hf', 105146));
      case 'star12':
        p.star(12, part('adj', 37500, 0.5));
      case 'star16':
        p.star(16, part('adj', 37500, 0.5));
      case 'star24':
        p.star(24, part('adj', 37500, 0.5));
      case 'star32':
        p.star(32, part('adj', 37500, 0.5));
      case 'leftRightArrow':
        final (d, head) = (
          h * part('adj1', 50000) / 2,
          side * part('adj2', 50000, most(w, 0.5)),
        );
        p.polygon([
          (0, y), (head, 0), (head, y - d), (w - head, y - d), (w - head, 0), //
          (w, y), (w - head, h), (w - head, y + d), (head, y + d), (head, h),
        ]);
      case 'upDownArrow':
        final (d, head) = (
          w * part('adj1', 50000) / 2,
          side * part('adj2', 50000, most(h, 0.5)),
        );
        p.polygon([
          (x, 0), (w, head), (x + d, head), (x + d, h - head), (w, h - head), //
          (x, h), (0, h - head), (x - d, h - head), (x - d, head), (0, head),
        ]);
      case 'notchedRightArrow':
        final (d, head) = (
          h * part('adj1', 50000) / 2,
          side * part('adj2', 50000, most(w)),
        );
        p.polygon([
          (0, y - d), (w - head, y - d), (w - head, 0), (w, y), //
          (w - head, h), (w - head, y + d), (0, y + d), //
          (h == 0 ? 0 : d * head / y, y),
        ]);
      case 'corner':
        final (up, across) = (
          side * part('adj1', 50000, most(h)),
          side * part('adj2', 50000, most(w)),
        );
        p.polygon([
          (0, 0), (across, 0), (across, h - up), (w, h - up), (w, h), (0, h), //
        ]);
      case 'halfFrame':
        final (down, across) = (
          side * part('adj1', 33333, most(h)),
          side * part('adj2', 33333, most(w)),
        );
        p.polygon([
          (0, 0), (w, 0), (h == 0 ? w : w - down * w / h, down), //
          (across, down), (across, w == 0 ? h : h - across * h / w), (0, h),
        ]);
      case 'leftBrace' || 'rightBrace':
        final tip = h * part('adj2', 50000);
        final d = math.min(
          side * part('adj1', 8333, 100),
          math.min(tip, h - tip) / 2,
        );
        p
          ..mirrored = preset == 'leftBrace'
          ..move(0, 0)
          ..arc(0, d, x, d, 270, 90)
          ..line(x, tip - d)
          ..arc(w, tip - d, x, d, 180, -90)
          ..arc(w, tip + d, x, d, 270, -90)
          ..line(x, h - d)
          ..arc(0, h - d, x, d, 0, 90);
      case 'leftBracket' || 'rightBracket':
        final d = math.min(side * part('adj', 8333, 100), y);
        p
          ..mirrored = preset == 'leftBracket'
          ..move(0, 0)
          ..arc(0, d, w, d, 270, 90)
          ..line(w, h - d)
          ..arc(0, h - d, w, d, 0, 90);
      case 'bracketPair':
        final d = side * part('adj', 16667, 0.5);
        p
          ..detail(d, h)
          ..arc(d, h - d, d, d, 90, 90)
          ..line(0, d)
          ..arc(d, d, d, d, 180, 90)
          ..detail(w - d, 0)
          ..arc(w - d, d, d, d, 270, 90)
          ..line(w, h - d)
          ..arc(w - d, h - d, d, d, 0, 90);
      case 'wedgeRectCallout':
        final (dx, dy) = (free('adj1', -20833), free('adj2', 62500));
        final tip = (x + w * dx, y + h * dy);
        final along = dy.abs() > dx.abs();
        final (a, b) = (w * (dx > 0 ? 7 : 2) / 12, h * (dy > 0 ? 7 : 2) / 12);
        p.polygon([
          (0, 0),
          if (along && dy <= 0) ...[(a, 0), tip, (a + w / 4, 0)],
          (w, 0),
          if (!along && dx > 0) ...[(w, b), tip, (w, b + h / 4)],
          (w, h),
          if (along && dy > 0) ...[(a + w / 4, h), tip, (a, h)],
          (0, h),
          if (!along && dx <= 0) ...[(0, b + h / 4), tip, (0, b)],
        ]);
      case 'wedgeRoundRectCallout':
        final (dx, dy) = (free('adj1', -20833), free('adj2', 62500));
        final d = side * part('adj3', 16667, 0.5);
        final along = dy.abs() > dx.abs();
        final (a, b) = (w * (dx > 0 ? 7 : 2) / 12, h * (dy > 0 ? 7 : 2) / 12);
        void tail(double fromX, double fromY, double toX, double toY) => p
          ..line(fromX, fromY)
          ..line(x + w * dx, y + h * dy)
          ..line(toX, toY);
        p.move(0, d);
        p.arc(d, d, d, d, 180, 90);
        if (along && dy <= 0) tail(a, 0, a + w / 4, 0);
        p.arc(w - d, d, d, d, 270, 90);
        if (!along && dx > 0) tail(w, b, w, b + h / 4);
        p.arc(w - d, h - d, d, d, 0, 90);
        if (along && dy > 0) tail(a + w / 4, h, a, h);
        p.arc(d, h - d, d, d, 90, 90);
        if (!along && dx <= 0) tail(0, b + h / 4, 0, b);
        p.close();
      case 'wedgeEllipseCallout':
        final (dx, dy) = (free('adj1', -20833) * w, free('adj2', 62500) * h);
        // The direction as the ellipse sees it, as if it were a circle.
        final angle = math.atan2(dy * w, dx * h) * 180 / math.pi;
        p
          ..move(x + dx, y + dy)
          ..turn(x, y, x, y, angle + 11, 338)
          ..close();
      case 'cloud' || 'cloudCallout':
        _cloud(p);
        if (preset == 'cloud') break;
        final (dx, dy) = (free('adj1', -20833) * w, free('adj2', 62500) * h);
        final length = math.sqrt(dx * dx + dy * dy);
        final angle = math.atan2(dy * w, dx * h);
        final (fromX, fromY) = (
          x + x * 0.9 * math.cos(angle),
          y + y * 0.9 * math.sin(angle),
        );
        if (length == 0) break;
        for (final (place, size) in [(0.35, 0.09), (0.68, 0.06), (1, 0.03)]) {
          final (cx, cy) = (
            fromX + (x + dx - fromX) * place,
            fromY + (y + dy - fromY) * place,
          );
          p.oval(cx, cy, side * size, side * size);
        }
      case 'can' || 'flowChartMagneticDisk':
        final d = preset == 'can'
            ? side * part('adj', 25000, most(h, 0.5)) / 2
            : h / 6;
        p
          ..move(0, d)
          ..arc(x, d, x, d, 180, 180)
          ..line(w, h - d)
          ..arc(x, h - d, x, d, 0, 180)
          ..close()
          ..detail(w, d)
          ..arc(x, d, x, d, 0, 180);
      case 'cube':
        final d = side * part('adj', 25000);
        p
          ..polygon([(0, d), (d, 0), (w, 0), (w, h - d), (w - d, h), (0, h)])
          ..detail(0, d)
          ..line(w - d, d)
          ..line(w, 0)
          ..detail(w - d, d)
          ..line(w - d, h);
      case 'foldedCorner':
        final d = side * part('adj', 16667, 0.5);
        p
          ..polygon([(0, 0), (w, 0), (w, h - d), (w - d, h), (0, h)])
          ..detail(w - d, h)
          ..line(w - d * 0.8, h - d * 0.8)
          ..line(w, h - d);
      case 'bevel':
        final d = side * part('adj', 12500, 0.5);
        p
          ..polygon([(0, 0), (w, 0), (w, h), (0, h)])
          ..polygon([(d, d), (w - d, d), (w - d, h - d), (d, h - d)]);
        for (final (from, to) in [
          ((0.0, 0.0), (d, d)),
          ((w, 0.0), (w - d, d)),
          ((w, h), (w - d, h - d)),
          ((0.0, h), (d, h - d)),
        ]) {
          p
            ..detail(from.$1, from.$2)
            ..line(to.$1, to.$2);
        }
      case 'heart':
        p
          ..move(x, h / 4)
          ..curve(x + w * 10 / 48, -h / 3, x + w * 49 / 48, h / 4, x, h)
          ..curve(x - w * 49 / 48, h / 4, x - w * 10 / 48, -h / 3, x, h / 4)
          ..close();
      case 'lightningBolt':
        p.grid(21600, 21600, const [
          (8472, 0), (12860, 6080), (11050, 6797), (16577, 12007), //
          (14767, 12877), (21600, 21600), (10012, 14915), (12222, 13987), //
          (5022, 9705), (7602, 8382), (0, 3890),
        ]);
      case 'round1Rect':
        p.corners([0, side * part('adj', 16667, 0.5), 0, 0], round: 2);
      case 'round2SameRect':
        final (top, bottom) = (
          side * part('adj1', 16667, 0.5),
          side * part('adj2', 0, 0.5),
        );
        p.corners([top, top, bottom, bottom], round: 15);
      case 'round2DiagRect':
        final (one, two) = (
          side * part('adj1', 16667, 0.5),
          side * part('adj2', 0, 0.5),
        );
        p.corners([one, two, one, two], round: 15);
      case 'snipRoundRect':
        p.corners([
          side * part('adj1', 16667, 0.5),
          side * part('adj2', 16667, 0.5),
          0,
          0,
        ], round: 1);
      case 'plaque':
        final d = side * part('adj', 16667, 0.5);
        p
          ..move(0, d)
          ..turn(0, 0, d, d, 90, -90)
          ..turn(w, 0, d, d, 180, -90)
          ..turn(w, h, d, d, 270, -90)
          ..turn(0, h, d, d, 0, -90)
          ..close();
      case 'sun':
        final size = part('adj', 25000, 0.46875).clamp(0.125, 0.46875);
        final reach = 0.5 - size;
        final near = (0.5 - reach * 0.92388) * 0.75;
        final far = (0.5 - reach * 0.38269) * 0.75;
        for (final (tip, one, two) in [
          ((1.0, 0.5), (1 - near, 0.875 - far), (1 - near, far + 0.125)),
          (
            (0.85352, 0.14644),
            (0.96338 - near, far + 0.03662),
            (0.96338 - far, near + 0.03662),
          ),
        ]) {
          for (var i = 0; i < 4; i++) {
            // The same four times, by a quarter each.
            (double, double) turned((double, double) point) {
              var (px, py) = point;
              for (var n = 0; n < i; n++) {
                (px, py) = (1 - py, px);
              }
              return (px * w, py * h);
            }

            p.polygon([turned(tip), turned(one), turned(two)]);
          }
        }
        p.oval(x, y, w * reach, h * reach);
      case 'wave' || 'doubleWave':
        final waves = preset == 'wave' ? 1 : 2;
        final high = h * part('adj1', waves == 1 ? 12500 : 6250, 0.2);
        final far = high * 10 / 3;
        p.move(0, high);
        for (var i = 0; i < waves; i++) {
          final (from, wide) = (w * i / waves, w / waves);
          p.curve(
            from + wide / 3,
            high - far,
            from + wide * 2 / 3,
            high + far,
            from + wide,
            high,
          );
        }
        p.line(w, h - high);
        for (var i = waves; i > 0; i--) {
          final (from, wide) = (w * i / waves, w / waves);
          p.curve(
            from - wide / 3,
            h - high + far,
            from - wide * 2 / 3,
            h - high - far,
            from - wide,
            h - high,
          );
        }
        p.close();
      case 'irregularSeal1':
        p.grid(21600, 21600, const [
          (10800, 5800), (14522, 0), (14155, 5325), (18380, 4457), //
          (16702, 7315), (21097, 8137), (17607, 10475), (21600, 13290),
          (16837, 12942), (18145, 18095), (14020, 14457), (13247, 19737),
          (10532, 14935), (8485, 21600), (7715, 15627), (4762, 17617),
          (5667, 13937), (135, 14587), (3722, 11775), (0, 8615),
          (4627, 7617), (370, 2295), (7312, 6320), (8352, 2295),
        ]);
      case 'irregularSeal2':
        p.grid(21600, 21600, const [
          (11462, 4342), (14790, 0), (14525, 5777), (18007, 3172), //
          (16380, 6532), (21600, 6645), (16985, 9402), (18270, 11290),
          (16380, 12310), (18877, 15632), (14640, 14350), (14942, 17370),
          (12180, 15935), (11612, 18842), (9872, 17370), (8700, 19712),
          (7527, 18125), (4917, 21600), (4805, 18240), (1285, 17825),
          (3330, 15370), (0, 12877), (3935, 11592), (1172, 8270),
          (5372, 7817), (4502, 3625), (8550, 6382), (9722, 1887),
        ]);
      case 'noSmoking':
        final d = side * part('adj', 18750, 0.5);
        final (rx, ry) = (x - d, y - d);
        p.oval(x, y, x, y);
        if (rx > 0 && ry > 0) {
          final open =
              math.asin((d / (rx + ry)).clamp(0.0, 1.0)) * 180 / math.pi;
          for (final from in [45 - open, 225 - open]) {
            final angle = from * math.pi / 180;
            p
              ..move(x + rx * math.cos(angle), y + ry * math.sin(angle))
              ..turn(x, y, rx, ry, from, 2 * open - 180)
              ..close();
          }
        }
      case 'blockArc':
        final start = (p.guides['adj1'] ?? 10800000) / 60000;
        final sweep = switch (((p.guides['adj2'] ?? 0) / 60000 - start) % 360) {
          0 => 360.0,
          final sweep => sweep,
        };
        final d = side * part('adj3', 25000, 0.5);
        p
          ..arc(x, y, x, y, start, sweep)
          ..arc(x, y, x - d, y - d, start + sweep, -sweep)
          ..close();
      case 'bracePair':
        final d = side * part('adj', 8333, 0.25);
        for (final right in [false, true]) {
          p.mirrored = right;
          p
            ..detail(2 * d, h)
            ..turn(2 * d, h - d, d, d, 90, 90)
            ..turn(0, y + d, d, d, 0, -90)
            ..turn(0, y - d, d, d, 90, -90)
            ..turn(2 * d, d, d, d, 180, 90);
        }
      case 'quadArrow':
        final (a, b, c) = (
          side * part('adj3', 22500, 0.5),
          side * part('adj2', 22500, 0.5),
          side * part('adj1', 22500) / 2,
        );
        p.polygon([
          (0, y), (a, y - b), (a, y - c), (x - c, y - c), (x - c, a), //
          (x - b, a), (x, 0), (x + b, a), (x + c, a), (x + c, y - c),
          (w - a, y - c), (w - a, y - b), (w, y), (w - a, y + b),
          (w - a, y + c), (x + c, y + c), (x + c, h - a), (x + b, h - a),
          (x, h), (x - b, h - a), (x - c, h - a), (x - c, y + c),
          (a, y + c), (a, y + b),
        ]);
      case 'bentUpArrow':
        final thick = side * part('adj1', 25000, 0.5);
        final half = side * part('adj2', 25000, 0.5);
        final tip = side * part('adj3', 25000, 0.5);
        final (left, right) = (w - half - thick / 2, w - half + thick / 2);
        p.polygon([
          (0, h - thick),
          (left, h - thick),
          (left, tip),
          (w - 2 * half, tip), //
          (w - half, 0), (w, tip), (right, tip), (right, h), (0, h),
        ]);
      case 'bentArrow':
        final thick = side * part('adj1', 25000, 0.5);
        final half = side * part('adj2', 25000, 0.5);
        final tip = w - side * part('adj3', 25000, 0.5);
        final top = half - thick / 2;
        final outer = side * part('adj4', 43750);
        final inner = math.max(0.0, outer - thick);
        p
          ..move(0, h)
          ..turn(outer, top + outer, outer, outer, 180, 90)
          ..open([
            (tip, top), (tip, 0), (w, half), (tip, 2 * half), //
            (tip, top + thick),
          ], joined: true)
          ..turn(thick + inner, top + thick + inner, inner, inner, 270, -90)
          ..line(thick, h)
          ..close();
      case 'stripedRightArrow':
        final half = h * part('adj1', 50000) / 2;
        final tip = w - side * part('adj2', 50000, most(w, 0.84375));
        final unit = side / 32;
        for (final (from, to) in [(0.0, unit), (unit * 2, unit * 4)]) {
          p.polygon([
            (from, y - half), (to, y - half), (to, y + half), //
            (from, y + half),
          ]);
        }
        p.polygon([
          (unit * 5, y - half), (tip, y - half), (tip, 0), (w, y), //
          (tip, h), (tip, y + half), (unit * 5, y + half),
        ]);
      case 'donut':
        final d = side * part('adj', 25000, 0.5);
        p
          ..oval(x, y, x, y)
          ..oval(x, y, x - d, y - d, inside: true);
      case 'frame':
        final d = side * part('adj1', 12500, 0.5);
        p
          ..polygon([(0, 0), (w, 0), (w, h), (0, h)])
          ..polygon([(d, d), (d, h - d), (w - d, h - d), (w - d, d)]);
      case 'smileyFace':
        final smile = h * free('adj', 4653);
        p
          ..oval(x, y, x, y)
          ..oval(w * 0.3398, h * 0.3505, w * 0.0521, h * 0.0521, inside: true)
          ..oval(w * 0.6602, h * 0.3505, w * 0.0521, h * 0.0521, inside: true)
          ..detail(w * 0.23, h * 0.7646 - smile)
          ..curve(
            w * 0.41,
            h * 0.7646 + smile * 5 / 3,
            w * 0.59,
            h * 0.7646 + smile * 5 / 3,
            w * 0.77,
            h * 0.7646 - smile,
          );
      case 'arc' || 'pie' || 'chord':
        final (from, to) = switch (preset) {
          'arc' => (16200000, 0),
          'pie' => (0, 16200000),
          _ => (2700000, 16200000),
        };
        final start = (p.guides['adj1'] ?? from) / 60000;
        final end = (p.guides['adj2'] ?? to) / 60000;
        if (preset == 'pie') p.move(x, y);
        p.arc(x, y, x, y, start, (end - start) % 360);
        if (preset != 'arc') p.close();
      case 'moon':
        final inner = w * part('adj', 50000, 0.875);
        // The inner side is part of an ellipse through both tips.
        p
          ..move(w, h)
          ..arc(w, y, w, y, 90, 180);
        for (var i = 1; i < 24; i++) {
          final angle = math.pi * i / 24;
          p.line(w - (w - inner) * math.sin(angle), y - y * math.cos(angle));
        }
        p.close();
      case 'teardrop':
        final reach = part('adj', 100000, 2);
        p
          ..move(0, y)
          ..arc(x, y, x, y, 180, 90)
          ..curve(
            x + x * reach / 3,
            0,
            x + x * reach * 2 / 3,
            y - y * reach,
            x + x * reach,
            y - y * reach,
          )
          ..curve(x + x * reach, y - y * reach * 2 / 3, w, y / 3 * 2, w, y)
          ..arc(x, y, x, y, 0, 180)
          ..close();
      case 'flowChartDocument':
        p
          ..move(0, 0)
          ..line(w, 0)
          ..line(w, h * 17322 / 21600)
          ..curve(x, h * 17322 / 21600, x, h * 23922 / 21600, 0, h * 0.93389)
          ..close();
      case 'flowChartPreparation':
        p.grid(10, 10, const [
          (0, 5),
          (2, 0),
          (8, 0),
          (10, 5),
          (8, 10),
          (2, 10),
        ]);
      case 'flowChartInputOutput':
        p.polygon([(w / 5, 0), (w, 0), (w * 4 / 5, h), (0, h)]);
      case 'flowChartManualInput':
        p.grid(5, 5, const [(0, 1), (5, 0), (5, 5), (0, 5)]);
      case 'flowChartManualOperation':
        p.grid(5, 5, const [(0, 0), (5, 0), (4, 5), (1, 5)]);
      case 'flowChartMerge':
        p.grid(2, 2, const [(0, 0), (2, 0), (1, 2)]);
      case 'flowChartOffpageConnector':
        p.grid(10, 10, const [(0, 0), (10, 0), (10, 8), (5, 10), (0, 8)]);
      case 'flowChartPunchedCard':
        p.grid(5, 5, const [(0, 1), (1, 0), (5, 0), (5, 5), (0, 5)]);
      case 'flowChartCollate':
        p.grid(2, 2, const [(0, 0), (2, 0), (1, 1), (2, 2), (0, 2), (1, 1)]);
      case 'flowChartDelay':
        p
          ..move(0, 0)
          ..line(x, 0)
          ..arc(x, y, x, y, 270, 180)
          ..line(0, h)
          ..close();
      case 'flowChartPredefinedProcess' || 'flowChartInternalStorage':
        p.polygon([(0, 0), (w, 0), (w, h), (0, h)]);
        p
          ..detail(w / 8, 0)
          ..line(w / 8, h);
        if (preset == 'flowChartInternalStorage') {
          p
            ..detail(0, h / 8)
            ..line(w, h / 8);
        } else {
          p
            ..detail(w * 7 / 8, 0)
            ..line(w * 7 / 8, h);
        }
      case 'flowChartOr' || 'flowChartSummingJunction':
        p.oval(x, y, x, y);
        final d = preset == 'flowChartOr' ? 0.0 : 45.0;
        for (final angle in [d, d + 90]) {
          final (cos, sin) = (
            x * math.cos(angle * math.pi / 180),
            y * math.sin(angle * math.pi / 180),
          );
          p
            ..detail(x - cos, y - sin)
            ..line(x + cos, y + sin);
        }
      case 'bentConnector2':
        p.open([(0, 0), (w, 0), (w, h)]);
      case 'bentConnector3':
        final a = w * free('adj1', 50000);
        p.open([(0, 0), (a, 0), (a, h), (w, h)]);
      case 'bentConnector4':
        final (a, b) = (w * free('adj1', 50000), h * free('adj2', 50000));
        p.open([(0, 0), (a, 0), (a, b), (w, b), (w, h)]);
      case 'bentConnector5':
        final (a, b, c) = (
          w * free('adj1', 50000),
          h * free('adj2', 50000),
          w * free('adj3', 50000),
        );
        p.open([(0, 0), (a, 0), (a, b), (c, b), (c, h), (w, h)]);
      case 'curvedConnector2':
        p
          ..move(0, 0)
          ..curve(x, 0, w, y, w, h);
      case 'curvedConnector3':
        final a = w * free('adj1', 50000);
        p
          ..move(0, 0)
          ..curve(a / 2, 0, a, h / 4, a, y)
          ..curve(a, h * 3 / 4, (w + a) / 2, h, w, h);
      default:
        return false;
    }
    return true;
  }

  /// The arcs of a cloud, each with its size, where it starts and how far it
  /// goes.
  static void _cloud(_Path p) {
    const arcs = [
      (6753, 9190, -11429249, 7426832),
      (5333, 7267, -8646143, 5396714),
      (4365, 5945, -8748475, 5983381),
      (4857, 6595, -7859164, 7034504),
      (5333, 7273, -4722533, 6541615),
      (6775, 9220, -2776035, 7816140),
      (5785, 7867, 37501, 6842000),
      (6752, 9215, 1347096, 6910353),
      (7720, 10543, 3974558, 4542661),
      (4360, 5918, -16496525, 8804134),
      (4345, 5945, -14809710, 9151131),
    ];
    final (sx, sy) = (p.w / 43200, p.h / 43200);
    p.move(3900 * sx, 14370 * sy);
    for (final (wide, high, start, sweep) in arcs) {
      p.arcFrom(wide * sx, high * sy, start / 60000, sweep / 60000);
    }
    p.close();
  }
}

class _Path {
  _Path(this.w, this.h, this.guides);

  final double w;
  final double h;
  final Map<String, int> guides;
  final points = <PmlPathPoint>[];

  /// Whether left and right change places.
  bool mirrored = false;

  double _x = 0;
  double _y = 0;

  void _add(double x, double y, {bool move = false}) {
    _x = x;
    _y = y;
    points.add(
      PmlPathPoint((mirrored ? w - x : x).round(), y.round(), move: move),
    );
  }

  void move(double x, double y) => _add(x, y, move: true);

  void line(double x, double y) => _add(x, y);

  void close() => points.add(const PmlPathPoint(0, 0, close: true));

  void open(List<(double, double)> points, {bool joined = false}) {
    for (final (index, (x, y)) in points.indexed) {
      _add(x, y, move: index == 0 && !joined);
    }
  }

  void polygon(List<(double, double)> points) {
    open(points);
    close();
  }

  void grid(int wide, int high, List<(int, int)> points) =>
      polygon([for (final (x, y) in points) (x * w / wide, y * h / high)]);

  /// A rectangle without its corners: top left, top right, and on. The bits of
  /// [round] tell which of them are round.
  void corners(List<double> sizes, {int round = 0}) {
    final [a, b, c, d] = sizes;
    for (final (index, (size, cx, cy, from, to)) in [
      (a, a, a, (0.0, a), (a, 0.0)),
      (b, w - b, b, (w - b, 0.0), (w, b)),
      (c, w - c, h - c, (w, h - c), (w - c, h)),
      (d, d, h - d, (d, h), (0.0, h - d)),
    ].indexed) {
      _add(from.$1, from.$2, move: index == 0);
      if (size <= 0) continue;
      if (round & 1 << index == 0) {
        _add(to.$1, to.$2);
      } else {
        turn(cx, cy, size, size, 180.0 + 90 * index, 90);
      }
    }
    close();
  }

  void star(int tips, double inner, {double wide = 1, double high = 1}) {
    final (cx, cy) = (w / 2, h / 2 * high);
    final (rx, ry) = (w / 2 * wide, h / 2 * high);
    polygon([
      for (var i = 0; i < tips * 2; i++)
        () {
          final angle = (i / tips - 0.5) * math.pi;
          final size = i.isEven ? 1 : inner * 2;
          return (
            cx + rx * size * math.cos(angle),
            cy + ry * size * math.sin(angle),
          );
        }(),
    ]);
  }

  void curve(double x1, double y1, double x2, double y2, double x, double y) {
    const steps = 16;
    final (fromX, fromY) = (_x, _y);
    for (var i = 1; i <= steps; i++) {
      final t = i / steps;
      final u = 1 - t;
      double at(double a, double b, double c, double d) =>
          u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d;
      _add(at(fromX, x1, x2, x), at(fromY, y1, y2, y));
    }
  }

  int? _detail;

  /// Lines from here on are drawn, but are no edges of an area: they go there
  /// and back. The last ones end with [detail] of -1.
  void detail(double x, [double y = 0]) {
    if (_detail case final start?) {
      points.addAll(points.sublist(start, points.length - 1).reversed.toList());
      final first = points.length - 1;
      if (points[first].move) {
        points[first] = PmlPathPoint(points[first].x, points[first].y);
      }
      _detail = null;
    }
    if (x < 0) return;
    _detail = points.length;
    move(x, y);
  }

  /// Part of an ellipse around [cx], [cy], by the angles that are seen, in
  /// degrees clockwise from the right.
  void arc(
    double cx,
    double cy,
    double rx,
    double ry,
    double start,
    double sweep,
  ) {
    final from = _parameter(start, rx, ry);
    var to = _parameter(start + sweep, rx, ry);
    // What is seen and what is counted differ by less than a quarter.
    to += ((sweep - (to - from)) / 360).round() * 360;
    turn(cx, cy, rx, ry, from, to - from);
  }

  /// The same from the current point, which is at [start] of the ellipse.
  void arcFrom(double rx, double ry, double start, double sweep) {
    final angle = _parameter(start, rx, ry) * math.pi / 180;
    arc(
      _x - rx * math.cos(angle),
      _y - ry * math.sin(angle),
      rx,
      ry,
      start,
      sweep,
    );
  }

  static double _parameter(double angle, double rx, double ry) {
    if (rx <= 0 || ry <= 0) return angle;
    final radians = angle * math.pi / 180;
    final found =
        math.atan2(rx * math.sin(radians), ry * math.cos(radians)) *
        180 /
        math.pi;
    return found + ((angle - found) / 360).round() * 360;
  }

  /// Part of an ellipse as if it were a circle that is stretched.
  void turn(
    double cx,
    double cy,
    double rx,
    double ry,
    double start,
    double sweep,
  ) {
    final steps = math.max(2, (sweep.abs() / PresetPaths._step).ceil());
    for (var i = 0; i <= steps; i++) {
      final angle = (start + sweep * i / steps) * math.pi / 180;
      _add(
        cx + rx * math.cos(angle),
        cy + ry * math.sin(angle),
        move: points.isEmpty,
      );
    }
  }

  void oval(double cx, double cy, double rx, double ry, {bool inside = false}) {
    move(cx + rx, cy);
    turn(cx, cy, rx, ry, 0, inside ? -360 : 360);
    close();
  }
}
