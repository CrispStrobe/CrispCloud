part of 'formula_functions.dart';

/// Statistical compatibility names and the right-tailed F quantile.
abstract final class _BatchLegacyInference {
  static const functions = {
    'TDIST',
    'TINV',
    'TTEST',
    'CHIDIST',
    'CHIINV',
    'CHITEST',
    'FDIST',
    'FINV',
    'FTEST',
    'ZTEST',
    'CONFIDENCE',
    'F.INV.RT',
  };

  static Iterable<FormulaNode> spillOperands(
    String name,
    List<FormulaNode> args,
  ) => switch (name) {
    'TTEST' => args.skip(2),
    'ZTEST' => args.skip(1),
    'CHITEST' || 'FTEST' => const <FormulaNode>[],
    _ => args,
  };

  static Object? call(String name, List<FormulaNode> args, FormulaContext ctx) {
    return switch (name) {
      'TDIST' => _tDistribution(args, ctx),
      'TINV' => _BatchHypothesis.call('T.INV.2T', args, ctx),
      'TTEST' => _BatchHypothesis.call('T.TEST', args, ctx),
      'CHIDIST' => _BatchHypothesis.call('CHISQ.DIST.RT', args, ctx),
      'CHIINV' => _BatchHypothesis.call('CHISQ.INV.RT', args, ctx),
      'CHITEST' => _BatchHypothesis.call('CHISQ.TEST', args, ctx),
      'FDIST' => _BatchModels._fDistribution('F.DIST.RT', args, ctx),
      'FINV' || 'F.INV.RT' => _inverseF(args, ctx),
      'FTEST' => _BatchModels._fTest(args, ctx),
      'ZTEST' => _BatchModels._zTest(args, ctx),
      'CONFIDENCE' => _BatchProbability.call('CONFIDENCE.NORM', args, ctx),
      _ => throw StateError(
        'Unknown statistical compatibility function: $name',
      ),
    };
  }

  static Object _tDistribution(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length != 3) return _BatchHypothesis._valueError;
    return _BatchHypothesis._broadcast(args, ctx, (values) {
      final x = _BatchStatistics._number(values[0]);
      if (x is! double) return x;
      final degrees = _BatchStatistics._number(values[1]);
      if (degrees is! double) return degrees;
      final tails = _BatchStatistics._number(values[2]);
      if (tails is! double) return tails;
      final df = degrees.truncateToDouble();
      final tailCount = tails.truncateToDouble();
      if (x < 0 || df < 1 || (tailCount != 1 && tailCount != 2)) {
        return _BatchHypothesis._numberError;
      }
      return _BatchHypothesis._studentMass(x, df, ctx) * (tailCount / 2);
    });
  }

  static Object _inverseF(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length != 3) return _BatchHypothesis._valueError;
    return _BatchHypothesis._broadcast(args, ctx, (values) {
      final p = _BatchStatistics._number(values[0]);
      if (p is! double) return p;
      final first = _BatchStatistics._number(values[1]);
      if (first is! double) return first;
      final second = _BatchStatistics._number(values[2]);
      if (second is! double) return second;
      final numerator = first.truncateToDouble();
      final denominator = second.truncateToDouble();
      if (p <= 0 ||
          p > 1 ||
          numerator < 1 ||
          numerator >= 1e10 ||
          denominator < 1 ||
          denominator >= 1e10) {
        return _BatchHypothesis._numberError;
      }
      if (p == 1) return 0;
      // Use the smaller of the two tail probabilities so that a small right
      // probability is never rounded away by subtracting it from one.
      final right = p <= 0.5;
      return _BatchHypothesis._positiveQuantile(
        right ? p : 1 - p,
        (x) => _BatchModels._fTail(
          math.log(x),
          numerator / 2,
          denominator / 2,
          ctx,
          right: right,
        ),
        ctx,
        increasing: !right,
      );
    });
  }
}
