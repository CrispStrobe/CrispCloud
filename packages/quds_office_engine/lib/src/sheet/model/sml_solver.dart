import 'dart:math' as math;

import '../formula/formula_eval.dart';
import 'sml_workbook.dart';

/// Goal Seek / one-variable solver.
abstract final class SmlSolver {
  /// Changes [changing] until [target] has the value [goal]. If that cannot be
  /// reached, the cell keeps what it had, and the result is false.
  static bool goalSeek({
    required SmlWorkbook workbook,
    required SmlWorksheet sheet,
    required SmlCellRef target,
    required SmlCellRef changing,
    required double goal,
    double tolerance = 1e-6,
    int iterations = 40,
  }) {
    final SmlCell change = sheet.cell(changing);
    final before = change.copy();
    // How far the result is from the goal, or null if it is no number.
    double? miss(double value) {
      change
        ..formula = null
        ..type = SmlCellType.number
        ..value = value;
      FormulaEvaluator.recalculate(workbook);
      final result = sheet.cell(target).asNumber;
      return result == null || !result.isFinite ? null : result - goal;
    }

    bool found(double? miss) => miss != null && miss.abs() <= tolerance;

    final start = before.asNumber ?? 0;
    final atStart = miss(start);
    if (found(atStart)) return true;

    // Follows the slope from the present value, which leads to a solution on
    // the same side of a curve.
    if (atStart != null) {
      var (last, lastMiss) = (start, atStart);
      var value = start + math.max(start.abs() / 1000, 0.001);
      for (var i = 0; i < 60; i++) {
        final now = miss(value);
        if (found(now)) return true;
        if (now == null || now == lastMiss) break;
        final next = value - now * (value - last) / (now - lastMiss);
        if (!next.isFinite || next.abs() > 1e15) break;
        (last, lastMiss, value) = (value, now, next);
      }
    }

    // Looks for a place on both sides where the result crosses the goal, first
    // nearby. A rising and a falling result are both fine.
    final between = <(double, double, double)>[];
    var best = (start, atStart?.abs() ?? double.infinity);
    for (final sign in [1, -1]) {
      var last = start;
      var lastMiss = atStart;
      for (
        var step = math.max(start.abs() / 100, 0.01);
        step <= 1e13;
        step *= 2
      ) {
        final value = start + sign * step;
        final now = miss(value);
        if (found(now)) return true;
        if (now != null) {
          if (now.abs() < best.$2) best = (value, now.abs());
          if (lastMiss != null && now.isNegative != lastMiss.isNegative) {
            between.add((last, value, lastMiss));
            break;
          }
        }
        last = value;
        lastMiss = now;
      }
    }
    between.sort(
      (a, b) => (a.$2 - start).abs().compareTo((b.$2 - start).abs()),
    );
    // The result may also jump over the goal, as 1/x does at zero.
    for (var (low, high, lowMiss) in between) {
      for (var i = 0; i < math.max(iterations, 200); i++) {
        final value = (low + high) / 2;
        if (value == low || value == high) break;
        final now = miss(value);
        if (found(now)) return true;
        if (now == null) break;
        if (now.abs() < best.$2) best = (value, now.abs());
        if (now.isNegative == lowMiss.isNegative) {
          low = value;
          lowMiss = now;
        } else {
          high = value;
        }
      }
    }
    if (between.isEmpty) {
      // The result may only touch the goal, as a square touches zero.
      var width = math.max((best.$1 - start).abs(), 1.0);
      for (var i = 0; i < 400 && width > 1e-12; i++) {
        final old = best;
        for (final value in [old.$1 - width, old.$1 + width]) {
          final now = miss(value);
          if (found(now)) return true;
          if (now != null && now.abs() < best.$2) best = (value, now.abs());
        }
        if (best.$1 == old.$1) width /= 2;
      }
    }
    // Very large results cannot be met to the last digit.
    if (best.$2 <= math.max(tolerance * 10, goal.abs() * 1e-9)) {
      miss(best.$1);
      return true;
    }
    change.assign(before);
    FormulaEvaluator.recalculate(workbook);
    return false;
  }
}
