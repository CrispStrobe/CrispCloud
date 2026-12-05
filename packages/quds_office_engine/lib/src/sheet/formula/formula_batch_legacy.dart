part of 'formula_functions.dart';

abstract final class _BatchLegacy {
  static const targets = {
    'PERCENTILE': 'PERCENTILE.INC',
    'QUARTILE': 'QUARTILE.INC',
    'RANK': 'RANK.EQ',
    'PERCENTRANK': 'PERCENTRANK.INC',
    'NORMDIST': 'NORM.DIST',
    'NORMINV': 'NORM.INV',
    'NORMSDIST': 'NORM.S.DIST',
    'NORMSINV': 'NORM.S.INV',
    'LOGNORMDIST': 'LOGNORM.DIST',
    'LOGINV': 'LOGNORM.INV',
    'POISSON': 'POISSON.DIST',
    'EXPONDIST': 'EXPON.DIST',
  };

  static Object? call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final target = targets[name]!;
    if (name == 'NORMSDIST' || name == 'LOGNORMDIST') {
      final count = name == 'NORMSDIST' ? 1 : 3;
      if (args.length != count) return const FormulaErrorValue('#VALUE!');
      // Both legacy signatures return the cumulative distribution.
      args = [...args, LiteralNode(true)];
    }
    if (_BatchStatistics.functions.contains(target)) {
      return _BatchStatistics.call(target, args, ctx);
    }
    if (_BatchUtility.functions.contains(target)) {
      return _BatchUtility.call(target, args, ctx);
    }
    if (_BatchDistributions.functions.contains(target)) {
      return _BatchDistributions.call(target, args, ctx);
    }
    return _BatchProbability.call(target, args, ctx);
  }

  static bool maySpill(String name, List<FormulaNode> args) {
    final target = targets[name];
    return target != null &&
        (_BatchUtility.maySpill(target, args) ||
            FormulaFunctions._arrayParameterMaySpill(target, args));
  }
}
