import 'dart:math' as math;

import '../serial/shape_anchor.dart';

/// Reads the outlines of OpenDocument shapes.
abstract final class OdsShapePath {
  static final _words = RegExp(
    r'\?[A-Za-z0-9_]+|\$[0-9]+|[a-z]{3,}|[-+]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][-+]?[0-9]+)?|[A-Z]',
  );
  static final _svgWords = RegExp(
    r'[-+]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][-+]?[0-9]+)?|[A-Za-z]',
  );
  static const _most = 20000;

  /// The outline in a `draw:enhanced-path`, whose numbers and names [value]
  /// knows, or null if there is nothing that it draws.
  static List<ShapeOutlinePart>? enhanced(
    String path,
    double Function(String word) value,
  ) {
    final pen = ShapePen();
    final words = [for (final word in _words.allMatches(path)) word[0]!];
    if (words.length > _most) return null;
    var at = 0;
    bool isStep(String word) =>
        word.length == 1 && word.codeUnitAt(0) >= 65 && word.codeUnitAt(0) < 91;
    List<double> take(int count) {
      final numbers = <double>[];
      while (numbers.length < count &&
          at < words.length &&
          !isStep(words[at])) {
        numbers.add(value(words[at++]));
      }
      return numbers.length == count ? numbers : const [];
    }

    while (at < words.length) {
      if (!isStep(words[at])) {
        at++;
        continue;
      }
      final step = words[at++];
      switch (step) {
        case 'Z':
          pen.close();
          continue;
        case 'N':
          pen.end();
          continue;
        case 'F':
          pen.leaveOut(area: true);
          continue;
        case 'S':
          pen.leaveOut(line: true);
          continue;
      }
      // The same step goes on for as long as there are numbers.
      for (var again = 0; at < words.length && !isStep(words[at]); again++) {
        final before = at;
        switch (step) {
          case 'M':
            if (take(2) case [final x, final y]) {
              again == 0 ? pen.move((x, y)) : pen.line((x, y));
            }
          case 'L':
            if (take(2) case [final x, final y]) pen.line((x, y));
          case 'C':
            if (take(6) case [
              final a,
              final b,
              final c,
              final d,
              final x,
              final y,
            ]) {
              pen.curve((a, b), (c, d), (x, y));
            }
          case 'Q':
            if (take(4) case [final a, final b, final x, final y]) {
              pen.pull((a, b), (x, y));
            }
          case 'X' || 'Y':
            if (take(2) case [final x, final y]) {
              pen.quarter((x, y), flat: (step == 'X') == again.isEven);
            }
          case 'T' || 'U':
            if (take(6) case [
              final x,
              final y,
              final rx,
              final ry,
              final from,
              final to,
            ]) {
              final sweep = to - from;
              pen.arc(
                (x, y),
                rx,
                ry,
                from * math.pi / 180,
                (sweep.abs() >= 360 ? 360 : sweep % 360) * math.pi / 180,
                joined: step == 'T',
              );
            }
          case 'A' || 'B' || 'W' || 'V':
            if (take(8) case [
              final a,
              final b,
              final c,
              final d,
              final e,
              final f,
              final x,
              final y,
            ]) {
              pen.arcBetween(
                (a, b),
                (c, d),
                (e, f),
                (x, y),
                clockwise: step == 'W' || step == 'V',
                joined: step == 'A' || step == 'W',
              );
            }
          case 'G':
            if (take(4) case [final rx, final ry, final from, final sweep]) {
              _arcFrom(pen, rx, ry, from, sweep);
            }
        }
        // Too few numbers, or a step that is not known.
        if (at == before) at++;
      }
    }
    pen.end();
    return pen.parts.isEmpty ? null : pen.parts;
  }

  /// An arc from where the pen is, by directions as they are seen.
  static void _arcFrom(
    ShapePen pen,
    double rx,
    double ry,
    double from,
    double sweep,
  ) {
    final start = pen.at ?? (0.0, 0.0);
    double turn(double degrees) {
      final seen = degrees * math.pi / 180;
      final turned = math.atan2(rx * math.sin(seen), ry * math.cos(seen));
      return turned +
          ((seen - turned) / (2 * math.pi)).roundToDouble() * 2 * math.pi;
    }

    final (first, last) = (turn(from), turn(from + sweep));
    pen.arc(
      (start.$1 - rx * math.cos(first), start.$2 - ry * math.sin(first)),
      rx,
      ry,
      first,
      last - first,
      joined: true,
    );
  }

  /// The outline in an `svg:d`.
  static List<ShapeOutlinePart>? svg(String path, {required bool filled}) {
    final words = [for (final word in _svgWords.allMatches(path)) word[0]!];
    if (words.length > _most) return null;
    final pen = ShapePen();
    if (!filled) pen.leaveOut(area: true);
    var at = 0;
    var (x, y) = (0.0, 0.0);
    (double, double) begin = (0, 0);
    (double, double)? pull;
    var last = '';
    var step = '';
    while (at < words.length) {
      final before = at;
      if (double.tryParse(words[at]) == null) step = words[at++];
      final kind = step.toUpperCase();
      final relative = kind != step;
      List<double> take(int count) {
        final numbers = [
          for (final word in words.skip(at).take(count)) ?double.tryParse(word),
        ];
        at += numbers.length;
        return numbers.length == count ? numbers : const [];
      }

      List<(double, double)> points(int count) {
        final numbers = take(count * 2);
        return [
          for (var i = 0; i + 1 < numbers.length; i += 2)
            relative
                ? (x + numbers[i], y + numbers[i + 1])
                : (numbers[i], numbers[i + 1]),
        ];
      }

      // Where the last curve would go on.
      (double, double) mirrored(String kinds) => switch (pull) {
        final pull? when kinds.contains(last) => (
          2 * x - pull.$1,
          2 * y - pull.$2,
        ),
        _ => (x, y),
      };

      (double, double)? to;
      switch (kind) {
        case 'M':
          if (points(1) case [final point]) {
            pen.move(point);
            to = begin = point;
            // Numbers without a letter are lines now.
            step = relative ? 'l' : 'L';
          }
        case 'L':
          if (points(1) case [final point]) pen.line(to = point);
        case 'H':
          if (take(1) case [final by]) {
            pen.line(to = (relative ? x + by : by, y));
          }
        case 'V':
          if (take(1) case [final by]) {
            pen.line(to = (x, relative ? y + by : by));
          }
        case 'C':
          if (points(3) case [final one, final two, final end]) {
            pen.curve(one, pull = two, to = end);
          }
        case 'S':
          final one = mirrored('CS');
          if (points(2) case [final two, final end]) {
            pen.curve(one, pull = two, to = end);
          }
        case 'Q':
          if (points(2) case [final by, final end]) {
            pen.pull(pull = by, to = end);
          }
        case 'T':
          final by = mirrored('QT');
          if (points(1) case [final end]) pen.pull(pull = by, to = end);
        case 'Z':
          pen.close();
          to = begin;
          step = '';
      }
      last = kind;
      if (to != null) (x, y) = to;
      if (at == before) at++;
    }
    pen.end();
    return pen.parts.isEmpty ? null : pen.parts;
  }

  /// The points of a `draw:points`.
  static List<ShapeOutlinePart>? points(String list, {required bool closed}) {
    final numbers = [
      for (final word in _svgWords.allMatches(list).take(_most))
        ?double.tryParse(word[0]!),
    ];
    if (numbers.length < 4) return null;
    final pen = ShapePen();
    if (!closed) pen.leaveOut(area: true);
    for (var i = 0; i + 1 < numbers.length; i += 2) {
      pen.line((numbers[i], numbers[i + 1]));
    }
    if (closed) pen.close();
    pen.end();
    return pen.parts;
  }
}

/// The numbers of a shape and the formulas in it.
class OdsShapeNumbers {
  OdsShapeNumbers({
    required this.box,
    required this.modifiers,
    required this.formulas,
    required double width,
    required double height,
    required bool stroked,
    required bool filled,
  }) : _names = {
         'left': box.left,
         'top': box.top,
         'right': box.right,
         'bottom': box.bottom,
         'xstretch': box.width / 2,
         'ystretch': box.height / 2,
         'width': box.width,
         'height': box.height,
         // In hundredths of a millimeter; these are pixels.
         'logwidth': width * 2540 / 96,
         'logheight': height * 2540 / 96,
         'hasstroke': stroked ? 1 : 0,
         'hasfill': filled ? 1 : 0,
         'pi': math.pi,
       };

  /// What the numbers of the outline count in.
  final math.Rectangle<double> box;
  final List<double> modifiers;

  /// The formulas by their names.
  final Map<String, String> formulas;
  final Map<String, double> _names;
  final _known = <String, double>{};
  final _open = <String>{};
  var _work = 0;

  static final _tokens = RegExp(
    r'[?$]?[A-Za-z0-9_.]+(?:(?<=[0-9.][eE])[-+][0-9]+)?|[-+*/(),]',
  );

  double value(String word) {
    if (word.startsWith('?')) return _formula(word.substring(1));
    if (word.startsWith(r'$')) {
      final index = int.tryParse(word.substring(1)) ?? -1;
      return index < 0 ? 0 : modifiers.elementAtOrNull(index) ?? 0;
    }
    return double.tryParse(word) ?? _names[word] ?? 0;
  }

  double _formula(String name) {
    if (_known[name] case final known?) return known;
    final formula = formulas[name];
    // One that needs itself has no value.
    if (formula == null || _open.length > 60 || !_open.add(name)) return 0;
    final tokens = [for (final match in _tokens.allMatches(formula)) match[0]!];
    _work += tokens.length;
    var result = 0.0;
    if (_work < 100000) {
      var at = 0;
      bool next(String token) {
        final found = at < tokens.length && tokens[at] == token;
        if (found) at++;
        return found;
      }

      late double Function(int depth) sum;
      double single(int depth) {
        if (at >= tokens.length || depth > 60) return 0;
        if (next('-')) return -single(depth + 1);
        if (next('+')) return single(depth + 1);
        if (next('(')) {
          final inner = sum(depth + 1);
          next(')');
          return inner;
        }
        final word = tokens[at++];
        if (!next('(')) return value(word);
        final [x, y, z] = [
          for (var i = 0; i < 3; i++)
            i == 0 || next(',') ? sum(depth + 1) : 0.0,
        ];
        next(')');
        return switch (word) {
          'abs' => x.abs(),
          'sqrt' => math.sqrt(math.max(0, x)),
          'sin' => math.sin(x),
          'cos' => math.cos(x),
          'tan' => math.tan(x),
          'atan' => math.atan(x),
          'atan2' => math.atan2(x, y),
          'min' => math.min(x, y),
          'max' => math.max(x, y),
          'if' => x > 0 ? y : z,
          _ => 0,
        };
      }

      double product(int depth) {
        var result = single(depth);
        while (true) {
          if (next('*')) {
            result *= single(depth);
          } else if (next('/')) {
            final by = single(depth);
            result = by == 0 ? 0 : result / by;
          } else {
            return result;
          }
        }
      }

      sum = (depth) {
        var result = product(depth);
        while (true) {
          if (next('+')) {
            result += product(depth);
          } else if (next('-')) {
            result -= product(depth);
          } else {
            return result;
          }
        }
      };
      result = sum(0);
    }
    _open.remove(name);
    return _known[name] = result.isFinite ? result : 0;
  }
}
