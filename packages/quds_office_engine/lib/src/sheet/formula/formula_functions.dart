import 'dart:math' as math;

import 'package:intl/intl.dart';

import '../../office/office_collation.dart';
import '../model/sml_analysis.dart';
import '../model/sml_workbook.dart';
import '../styles/number_section.dart';
import '../styles/sml_styles.dart';
import 'formula_ast.dart';
import 'formula_date_input.dart';
import 'formula_eval.dart';
import 'formula_refs.dart';
import 'formula_tables.dart';

part 'formula_lookups.dart';
part 'formula_array_text.dart';
part 'formula_batch_arrays.dart';
part 'formula_batch_bonds.dart';
part 'formula_batch_calendar.dart';
part 'formula_batch_complex.dart';
part 'formula_batch_conversion.dart';
part 'formula_batch_database.dart';
part 'formula_batch_distributions.dart';
part 'formula_batch_engineering.dart';
part 'formula_batch_finance.dart';
part 'formula_batch_hypothesis.dart';
part 'formula_batch_legacy.dart';
part 'formula_batch_legacy_inference.dart';
part 'formula_batch_math.dart';
part 'formula_batch_matrix.dart';
part 'formula_batch_probability.dart';
part 'formula_batch_regression.dart';
part 'formula_batch_securities.dart';
part 'formula_batch_special.dart';
part 'formula_batch_statistics.dart';
part 'formula_batch_trig.dart';
part 'formula_batch_units.dart';
part 'formula_batch_utility.dart';
part 'formula_lifting.dart';
part 'formula_batch_models.dart';
part 'formula_batch_modern.dart';

/// Broad catalog of spreadsheet functions (Excel-like names; not full Excel).
abstract final class FormulaFunctions {
  static const _numericAggregates = {
    'SUM',
    'PERCENTOF',
    'AVERAGE',
    'MIN',
    'MAX',
    'COUNT',
  };
  static const _multiCriteriaAggregates = {
    'COUNTIFS',
    'SUMIFS',
    'AVERAGEIFS',
    'MINIFS',
    'MAXIFS',
  };
  static const _sparseConditionalAggregates = {
    ..._multiCriteriaAggregates,
    'COUNTIF',
    'SUMIF',
    'AVERAGEIF',
  };
  static const _sparseAggregates = {
    ..._numericAggregates,
    ..._sparseConditionalAggregates,
    'COUNTA',
    'COUNTBLANK',
    'MODE',
    'MODE.SNGL',
    'SUBTOTAL',
  };

  /// Whether this argument names a range in a conditional aggregate.
  static bool conditionalRangeArgument(String function, int index) =>
      _multiCriteriaAggregates.contains(function) && function != 'COUNTIFS'
      ? index == 0 || index.isOdd
      : index.isEven;

  /// Whether the conditional evaluator reads ranges through the sparse resolver.
  static bool conditionalUsesSparseRanges(
    String function,
    List<FormulaNode> args,
  ) =>
      _sparseConditionalAggregates.contains(function) &&
      args.indexed.any(
        (arg) =>
            conditionalRangeArgument(function, arg.$1) &&
            arg.$2 is WholeAxisRangeNode,
      );

  /// These ranges are read through the runtime resolver only when needed.
  static bool usesLazyLookupRange(String operation, int index) =>
      switch (operation) {
        'INDEX' || 'TRIMRANGE' => index == 0,
        'LOOKUP' || 'XLOOKUP' => index == 1 || index == 2,
        'VLOOKUP' || 'HLOOKUP' || 'MATCH' || 'XMATCH' => index == 1,
        _ => false,
      };

  /// The unprefixed name used by the in-memory binding table.
  static String lambdaParameterName(String name) {
    final upper = name.toUpperCase();
    return upper.startsWith('_XLPM.') || upper.startsWith('_XLOP.')
        ? name.substring(6)
        : name;
  }

  /// Matches the supported function expression in an Excel defined name.
  static bool isLambdaDefinition(String formula) =>
      _BatchModern.isLambdaDefinition(formula);

  /// Evaluates a workbook lambda in its own lexical scope.
  static Object? namedLambda(String formula, FormulaContext ctx) =>
      _BatchModern.withBindings(
        ctx,
        const {},
        () => parseFormula(formula).eval(ctx),
      );

  /// Calls the lambda value supplied by a postfix invocation.
  static Object? invokeLambda(
    Object? callee,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) => _BatchModern.invoke(callee, args, ctx);

  /// Maps internal values to the errors and numbers stored in cells.
  static Object? lambdaCellResult(Object? value) => switch (value) {
    _FormulaLambda() => _emptyArray,
    _LambdaArgument.omitted => 0,
    _ => value,
  };

  /// call API.
  static Object? call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final typed = ctx.tracksErrorTypes;
    Object? evaluate() => ctx.finiteScalar(_call(name, args, ctx));
    final result = typed ? evaluate() : ctx.withErrorTypes(evaluate);
    return typed ? result : FormulaErrorValue.unwrap(result);
  }

  static Object? _call(
    String name,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    final String n = stripFutureFunctionPrefix(name.toUpperCase());
    final binding = lambdaParameterName(n);
    if (ctx.lets[binding] case final _FormulaLambda lambda) {
      return invokeLambda(lambda, args, ctx);
    }
    return _FormulaLifting.arrayFunctions.contains(n)
        ? ctx.inArrays(() => _callBuiltIn(n, binding, args, ctx))
        : _callBuiltIn(n, binding, args, ctx);
  }

  /// Functions of numbers only, for which a blank cell is zero and a text must
  /// be a number or a date.
  static const _numericArguments = {
    'ABS', 'ROUND', 'ROUNDUP', 'ROUNDDOWN', 'MOD', 'POWER', 'POW', 'SQRT', //
    'EXP', 'LN', 'LOG', 'LOG10', 'SIGN', 'INT', 'TRUNC', 'CEILING', 'FLOOR',
    'EVEN', 'ODD', 'FACT', 'QUOTIENT', 'MROUND', 'SIN', 'COS', 'TAN', 'TIME',
    'RANDBETWEEN', 'DATE', 'YEAR', 'MONTH', 'DAY', 'HOUR', 'MINUTE', 'SECOND',
    'WEEKDAY', 'EDATE', 'EOMONTH', 'NETWORKDAYS', 'DAYS', 'PV', 'FV', 'PMT',
    'FIXED', 'DOLLAR', 'CHAR', 'UNICHAR',
  };

  /// The characters 128 to 159 of CHAR and CODE.
  static const _windowsCharacters =
      '€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008dŽ\u008f\u0090‘’“”•–—˜™š›œ\u009džŸ';

  static Object? _callBuiltIn(
    String n,
    String binding,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    if (_FormulaLifting.call(n, args, ctx) case (final result,)) return result;
    if (_BatchLegacyInference.functions.contains(n)) {
      return _BatchLegacyInference.call(n, args, ctx);
    }
    if (_BatchLegacy.targets.containsKey(n)) {
      return _BatchLegacy.call(n, args, ctx);
    }
    if (_BatchBonds.functions.contains(n)) {
      return _BatchBonds.call(n, args, ctx);
    }
    if (_BatchModels.functions.contains(n)) {
      return _BatchModels.call(n, args, ctx);
    }
    if (_BatchModern.functions.contains(n)) {
      return _BatchModern.call(n, args, ctx);
    }
    if (_FormulaLookups.functions.contains(n)) {
      return _FormulaLookups.call(n, args, ctx);
    }
    if (_BatchUnits.functions.contains(n)) {
      return _BatchUnits.call(n, args, ctx);
    }
    if (_BatchComplex.functions.contains(n)) {
      return _BatchComplex.call(n, args, ctx);
    }
    if (_BatchDistributions.functions.contains(n)) {
      return _BatchDistributions.call(n, args, ctx);
    }
    if (_BatchDatabase.functions.contains(n)) {
      return _BatchDatabase.call(n, args, ctx);
    }
    if (_BatchEngineering.functions.contains(n)) {
      return _BatchEngineering.call(n, args, ctx);
    }
    if (_BatchHypothesis.functions.contains(n)) {
      return _BatchHypothesis.call(n, args, ctx);
    }
    if (_BatchUtility.functions.contains(n)) {
      return _BatchUtility.call(n, args, ctx);
    }
    if (_BatchProbability.functions.contains(n)) {
      return _BatchProbability.call(n, args, ctx);
    }
    if (_BatchRegression.functions.contains(n)) {
      return _BatchRegression.call(n, args, ctx);
    }
    if (_BatchSecurities.functions.contains(n)) {
      return _BatchSecurities.call(n, args, ctx);
    }
    if (_BatchSpecial.functions.contains(n)) {
      return _BatchSpecial.call(n, args, ctx);
    }
    if (_BatchStatistics.functions.contains(n)) {
      return _BatchStatistics.call(n, args, ctx);
    }
    if (_BatchCalendar.functions.contains(n)) {
      return _BatchCalendar.call(n, args, ctx);
    }
    if (_BatchArrays.functions.contains(n)) {
      return _BatchArrays.call(n, args, ctx);
    }
    if (_BatchConversion.functions.contains(n)) {
      return _BatchConversion.call(n, args, ctx);
    }
    if (_BatchFinance.functions.contains(n)) {
      return _BatchFinance.call(n, args, ctx);
    }
    if (_BatchMatrix.functions.contains(n)) {
      return _BatchMatrix.call(n, args, ctx);
    }
    if (_BatchTrig.functions.contains(n)) {
      return _BatchTrig.call(n, args, ctx);
    }
    if (_BatchMath.functions.contains(n)) {
      return _BatchMath.call(n, args, ctx);
    }
    // Defined lambdas bind independently of any LET names at the call site.
    if (ctx.workbook.formulaNames.isNotEmpty &&
        ctx.workbook.formulaNames.any(
          (item) =>
              item.name.toUpperCase() == binding &&
              isLambdaDefinition(item.formula),
        )) {
      final defined = ctx.workbook.definedName(binding, onSheet: ctx.sheet);
      if (defined is SmlFormulaName && isLambdaDefinition(defined.formula)) {
        return invokeLambda(namedLambda(defined.formula, ctx), args, ctx);
      }
    }
    if (!_sparseAggregates.contains(n) &&
        args.any((arg) => arg is WholeAxisRangeNode)) {
      return ctx.error(
        '#ERROR! Unsupported whole-row or whole-column operation',
        unsupported: true,
      );
    }
    if (n == 'LET') {
      return _let(args, ctx);
    }
    if (n == 'OFFSET') {
      final target = _offsetTarget(ctx, args);
      return target is FormulaNode ? evaluateArrayOperand(target, ctx) : target;
    }
    // Branching functions consume errors intentionally and evaluate only the
    // selected expression. An unused opaque name must not block a known result.
    if (n == 'IF') return _FormulaLifting.choose(args, ctx);
    if (n == 'IFERROR' || n == 'IFNA') {
      return _catchFormulaErrors(args, ctx, onlyNa: n == 'IFNA');
    }
    if (_multiCriteriaAggregates.contains(n)) {
      return _conditionalAggregate(ctx, args, operation: n);
    }
    if (n == 'SUMIF' || n == 'COUNTIF' || n == 'AVERAGEIF') {
      return _conditionalSingle(ctx, args, operation: n);
    }
    if (n == 'SUBTOTAL') return _subtotal(args, ctx);
    if (n == 'ROW' || n == 'COLUMN') {
      return _FormulaLifting.position(args, ctx, row: n == 'ROW');
    }
    if (n == 'CHOOSE') return _FormulaLifting.select(args, ctx);
    if (n == 'AVERAGEA' || n == 'MAXA' || n == 'MINA') {
      return _BatchSpecial._deviations(n, args, ctx);
    }
    switch (n) {
      case 'ANCHORARRAY':
        return _anchorArray(args, ctx);
      case 'FILTER':
        return _filterArray(args, ctx);
      case 'SORT':
        return _sortArray(args, ctx);
      case 'UNIQUE':
        return _uniqueArray(args, ctx);
      case 'TEXTBEFORE' || 'TEXTAFTER':
        return _textAtDelimiter(args, ctx, after: n == 'TEXTAFTER');
      case 'TEXTSPLIT':
        return _splitText(args, ctx);
    }
    if (n == 'PERCENTOF' && args.length != 2) return ctx.error('#VALUE!');
    final numericOnly = _numericAggregates.contains(n);
    var vals = n == 'CELL'
        ? _cellArguments(args, ctx)
        : args
              .map(
                (FormulaNode a) => a is WholeAxisRangeNode
                    ? a.sparseValues(ctx, numericOnly: numericOnly)
                    : const {'CONCAT', 'TEXTJOIN', 'SUMPRODUCT'}.contains(n)
                    ? evaluateArrayOperand(a, ctx)
                    : a.eval(ctx),
              )
              .toList();
    // Missing capability is never a native Excel error or ordinary text that
    // COUNT, ISERROR, lookups, Boolean or text functions may consume safely.
    final unsupported = FormulaErrorValue.unsupportedIn(vals);
    if (unsupported != null) return unsupported;
    // Aggregators must not ignore native errors as nonnumeric text, and text
    // functions must not turn them into ordinary strings. Error-looking text
    // remains text, including when returned by a named scalar constant.
    if (ctx.tracksErrorTypes &&
        <String>{
          'AND',
          'OR',
          'XOR',
          'NOT',
          'SUM',
          'PERCENTOF',
          'AVERAGE',
          'MIN',
          'MAX',
          'PRODUCT',
          'SUMPRODUCT',
          'SUMSQ',
          'ABS',
          'ROUND',
          'ROUNDUP',
          'ROUNDDOWN',
          'MOD',
          'POWER',
          'POW',
          'SQRT',
          'EXP',
          'LN',
          'LOG',
          'LOG10',
          'SIGN',
          'INT',
          'TRUNC',
          'CEILING',
          'FLOOR',
          'EVEN',
          'ODD',
          'FACT',
          'GCD',
          'LCM',
          'QUOTIENT',
          'MROUND',
          'MEDIAN',
          'MODE',
          'MODE.SNGL',
          'AVEDEV',
          'STDEV',
          'STDEVP',
          'VAR',
          'VARP',
          'RANDBETWEEN',
          'IRR',
          'TIME',
          'DAYS',
          'DATEDIF',
          'VALUE',
          'NUMBERVALUE',
          'CHAR',
          'CODE',
          'UNICHAR',
          'UNICODE',
          'LEN',
          'FIND',
          'SEARCH',
          'N',
          'ADDRESS',
          'FIXED',
          'DOLLAR',
          'RMB',
          'YEN',
          'BAHTTEXT',
          'DATE',
          'YEAR',
          'MONTH',
          'DAY',
          'HOUR',
          'MINUTE',
          'SECOND',
          'WEEKDAY',
          'PV',
          'FV',
          'PMT',
          'NPV',
          'SIN',
          'COS',
          'TAN',
          'EDATE',
          'EOMONTH',
          'NETWORKDAYS',
          'SEQUENCE',
          'CONCAT',
          'CONCATENATE',
          'TEXTJOIN',
          'LEFT',
          'RIGHT',
          'MID',
          'UPPER',
          'LOWER',
          'PROPER',
          'TRIM',
          'CLEAN',
          'REPLACE',
          'SUBSTITUTE',
          'REPT',
          'TEXT',
        }.contains(n)) {
      final errors = flattenValues(vals).whereType<FormulaErrorValue>();
      if (errors.isNotEmpty) {
        // Excel reports an error-valued input as #NUM! for PERCENTOF,
        // including errors stored in cells inside either input range.
        return n == 'PERCENTOF' ? ctx.error('#NUM!') : errors.first;
      }
    }
    if (_numericArguments.contains(n)) {
      vals = List.of(vals);
      for (final (i, value) in vals.indexed) {
        if (value == null) {
          vals[i] = 0;
        } else if (value is String) {
          vals[i] = ctx.textNumber(value);
          if (vals[i] == null) return ctx.error('#VALUE!');
        }
      }
    }
    switch (n) {
      case 'SUM' || 'AVERAGE' || 'MIN' || 'MAX' || 'COUNT':
        return _numericAggregate(n, args, vals, ctx);
      case 'PERCENTOF':
        final subset = ctx.finiteScalar(
          _numericAggregate('SUM', [args[0]], [vals[0]], ctx),
        );
        final total = ctx.finiteScalar(
          _numericAggregate('SUM', [args[1]], [vals[1]], ctx),
        );
        if (subset is! num) return subset;
        if (total is! num) return total;
        return total == 0 ? ctx.error('#DIV/0!') : subset / total;
      case 'ABS':
        return _n1(vals)?.abs();
      case 'ROUND':
        return _rounded(_n1(vals) ?? 0, _n(vals, 1) ?? 0, 0);
      case 'ROUNDUP':
        return _rounded(_n1(vals) ?? 0, _n(vals, 1) ?? 0, 1);
      case 'ROUNDDOWN':
        return _rounded(_n1(vals) ?? 0, _n(vals, 1) ?? 0, -1);
      case 'MOD':
        final double? a = _n(vals, 0);
        final double? b = _n(vals, 1);
        if (a == null || b == null || b == 0) {
          return const FormulaErrorValue('#DIV/0!');
        }
        if (!a.isFinite || !b.isFinite || !(a / b).isFinite) {
          return const FormulaErrorValue('#NUM!');
        }
        return a - b * (a / b).floor();
      case 'PRODUCT' || 'SUMSQ' || 'MEDIAN' || 'AVEDEV':
      case 'STDEV' || 'STDEVP' || 'VAR' || 'VARP':
        final numbers = _numbers(args, vals, ctx);
        return numbers is List<double> ? _statistic(n, numbers) : numbers;
      case 'POWER':
      case 'POW':
        return _powNum(_n(vals, 0) ?? 0, _n(vals, 1) ?? 0);
      case 'SQRT':
        final double? x = _n1(vals);
        return x == null || x < 0 ? const FormulaErrorValue('#NUM!') : _sqrt(x);
      case 'PI':
        return 3.141592653589793;
      case 'EXP':
        return _exp(_n1(vals) ?? 0);
      case 'LN':
        return _ln(_n1(vals) ?? 0);
      case 'LOG':
        return _log(_n1(vals) ?? 0, _n(vals, 1) ?? 10);
      case 'LOG10':
        return _log(_n1(vals) ?? 0, 10);
      case 'SIGN':
        final double? s = _n1(vals);
        return s == null ? 0 : (s > 0 ? 1 : (s < 0 ? -1 : 0));
      case 'INT':
        return _n1(vals)?.floorToDouble();
      case 'TRUNC':
        return _rounded(_n1(vals) ?? 0, _n(vals, 1) ?? 0, -1);
      case 'CEILING':
      case 'FLOOR':
        return _toMultiple(_n1(vals) ?? 0, _n(vals, 1) ?? 1, n == 'CEILING');
      case 'EVEN':
        return _evenOdd(_n1(vals) ?? 0, true);
      case 'ODD':
        return _evenOdd(_n1(vals) ?? 0, false);
      case 'FACT':
        return _fact(_n1(vals) ?? 0);
      case 'GCD':
        return _gcd(flattenNumbers(vals).map((double e) => e.toInt()).toList());
      case 'LCM':
        return _lcm(flattenNumbers(vals).map((double e) => e.toInt()).toList());
      case 'QUOTIENT':
        final double? qa = _n(vals, 0);
        final double? qb = _n(vals, 1);
        return (qa == null || qb == null || qb == 0)
            ? const FormulaErrorValue('#DIV/0!')
            : (qa / qb).truncate();
      case 'MROUND':
        final double? m = _n(vals, 1);
        if (m == null || m == 0) return 0;
        final amount = _n1(vals) ?? 0;
        if (amount * m < 0) return ctx.error('#NUM!');
        final digits = (amount / m).toStringAsPrecision(15);
        return double.parse(digits).round() * m;
      case 'SUMPRODUCT':
        return _sumproduct(vals, ctx);
      case 'MODE' || 'MODE.SNGL':
        return _mode(args, vals, ctx);
      case 'RAND':
        return math.Random().nextDouble();
      case 'RANDBETWEEN':
        final int lo = _n(vals, 0)?.toInt() ?? 0;
        final int hi = _n(vals, 1)?.toInt() ?? lo;
        if (hi <= lo) {
          return lo.toDouble();
        }
        return (lo + math.Random().nextInt(hi - lo + 1)).toDouble();
      case 'FORMULATEXT':
        return _formulatext(args, ctx);
      case 'TRANSPOSE':
        return _transpose(args, ctx);
      case 'IRR':
        return _irr(args, vals, ctx);
      case 'TIME':
        return _time(vals);
      case 'DAYS':
        return _days(vals, ctx.workbook.uses1904Dates);
      case 'DATEDIF':
        return _datedif(vals, ctx);
      case 'SHEET':
        if (_isExternal(args.firstOrNull, ctx)) {
          throw UnsupportedError('SHEET metadata for external references');
        }
        return (ctx.workbook.sheets.indexOf(ctx.sheet) + 1).toDouble();
      case 'SHEETS':
        if (_isExternal(args.firstOrNull, ctx)) {
          throw UnsupportedError('SHEETS metadata for external references');
        }
        return ctx.workbook.sheets.length.toDouble();
      case 'AND':
      case 'OR':
      case 'XOR':
        final logical = <bool>[];
        for (var i = 0; i < vals.length; i++) {
          final value = vals[i];
          final reference =
              args[i] is CellNode ||
              args[i] is ExternalReferenceNode ||
              args[i] is RangeNode ||
              args[i] is NamedRangeNode;
          for (final item in flattenValues(value)) {
            // Logical aggregators ignore empty/text cells in references.
            if ((value is List || reference) &&
                (item == null || item is String)) {
              continue;
            }
            final boolean = _logicalScalar(item);
            if (boolean == null) return ctx.error('#VALUE!');
            logical.add(boolean);
          }
        }
        if (logical.isEmpty) return ctx.error('#VALUE!');
        return n == 'AND'
            ? logical.every((value) => value)
            : n == 'OR'
            ? logical.any((value) => value)
            : logical.where((value) => value).length.isOdd;
      case 'NOT':
        if (vals.length != 1 || vals[0] is List || vals[0] is FormulaSpill) {
          return ctx.error('#VALUE!');
        }
        final boolean = _logicalScalar(vals[0]);
        return boolean == null ? ctx.error('#VALUE!') : !boolean;
      case 'TRUE':
        return true;
      case 'FALSE':
        return false;
      case 'IFS':
        for (int i = 0; i + 1 < vals.length; i += 2) {
          if (_truth(vals[i])) return vals[i + 1];
        }
        return const FormulaErrorValue('#N/A');
      case 'SWITCH':
        final Object? expr = vals.isEmpty ? null : vals[0];
        for (int i = 1; i + 1 < vals.length; i += 2) {
          if (formulaString(expr) == formulaString(vals[i])) return vals[i + 1];
        }
        return vals.length.isEven ? vals.last : const FormulaErrorValue('#N/A');
      case 'COUNTA':
        return flattenValues(vals).where((v) => v != null).length.toDouble();
      case 'COUNTBLANK':
        return _countBlank(args, vals, ctx);
      case 'CONCATENATE':
        return vals.map(formulaString).join();
      case 'CONCAT':
        return flattenValues(vals).map(formulaString).join();
      case 'LEFT' || 'RIGHT':
        final text = formulaString(vals.firstOrNull);
        final asked = vals.length < 2 || vals[1] == null ? 1 : _n(vals, 1);
        if (asked == null || asked < 0) return ctx.error('#VALUE!');
        final length = _clamp(asked.toInt(), text.length);
        return n == 'LEFT'
            ? text.substring(0, length)
            : text.substring(text.length - length);
      case 'MID':
        final text = formulaString(vals.firstOrNull);
        final from = _n(vals, 1);
        final asked = _n(vals, 2);
        if (from == null || from < 1 || asked == null || asked < 0) {
          return ctx.error('#VALUE!');
        }
        final start = _clamp(from.toInt() - 1, text.length);
        return text.substring(
          start,
          _clamp(start + asked.toInt(), text.length),
        );
      case 'LEN':
        return formulaString(vals[0]).length.toDouble();
      case 'TRIM':
        // Excel only trims and collapses ordinary U+0020 spaces.
        return formulaString(
          vals[0],
        ).split(' ').where((part) => part.isNotEmpty).join(' ');
      case 'UPPER':
        return formulaString(vals[0]).toUpperCase();
      case 'LOWER':
        return formulaString(vals[0]).toLowerCase();
      case 'PROPER':
        // Excel begins a word after every character other than a letter.
        return formulaString(
          vals[0],
        ).replaceAllMapped(_letters, (word) => _cap(word.group(0)!));
      case 'EXACT':
        return formulaString(vals[0]) ==
            formulaString(vals.length > 1 ? vals[1] : '');
      case 'FIND':
      case 'SEARCH':
        return _findText(vals, wildcard: n == 'SEARCH');
      case 'REPLACE':
        final String base = formulaString(vals[0]);
        final int rs = ((_n(vals, 1)?.toInt() ?? 1) - 1).clamp(0, base.length);
        final int rl = _n(vals, 2)?.toInt() ?? 0;
        return base.replaceRange(
          rs,
          (rs + rl).clamp(0, base.length),
          formulaString(vals.length > 3 ? vals[3] : ''),
        );
      case 'SUBSTITUTE':
        return _substitute(vals);
      case 'REPT':
        final String source = formulaString(vals[0]);
        final int repeat = _n(vals, 1)?.toInt() ?? 0;
        if (repeat < 0 || repeat > 32767 || source.length * repeat > 32767) {
          return const FormulaErrorValue('#VALUE!');
        }
        ctx.budget?.spendText(source.length * repeat);
        return List<String>.filled(repeat, source).join();
      case 'VALUE':
        final value = vals.firstOrNull;
        return switch (value) {
          null => 0.0,
          num() => value,
          String() => ctx.textNumber(value) ?? ctx.error('#VALUE!'),
          _ => ctx.error('#VALUE!'),
        };
      case 'NUMBERVALUE':
        return _numberValue(
          vals,
          ctx.workbook.uses1904Dates,
          ctx.workbook.formulaLocale ?? Intl.getCurrentLocale(),
        );
      case 'CHAR':
        final code = _n1(vals)?.truncate() ?? 0;
        if (code < 1 || code > 255) return ctx.error('#VALUE!');
        return code < 128 || code > 159
            ? String.fromCharCode(code)
            : _windowsCharacters[code - 128];
      case 'CODE':
        final text = formulaString(vals.firstOrNull);
        if (text.isEmpty) return ctx.error('#VALUE!');
        final known = _windowsCharacters.indexOf(text[0]);
        final code = known < 0 ? text.codeUnitAt(0) : known + 128;
        // Characters that the older character set does not have are a question
        // mark in it.
        return (code > 255 ? 63 : code).toDouble();
      case 'UNICHAR':
        final code = _n1(vals)?.truncate() ?? 0;
        return code < 1 || code > 0x10FFFF || code >= 0xD800 && code < 0xE000
            ? ctx.error('#VALUE!')
            : String.fromCharCode(code);
      case 'UNICODE':
        return formulaString(vals[0]).isEmpty
            ? 0.0
            : formulaString(vals[0]).runes.first.toDouble();
      case 'CLEAN':
        return formulaString(vals[0]).replaceAll(RegExp(r'[\x00-\x1F]'), '');
      case 'HYPERLINK':
        // Display text is the friendly name when provided; else the link.
        if (vals.length > 1 && vals[1] != null && '${vals[1]}'.isNotEmpty) {
          return formulaString(vals[1]);
        }
        return formulaString(vals.isEmpty ? null : vals[0]);
      case 'ADDRESS':
        {
          final int row = (_n(vals, 0) ?? 1).toInt();
          final int col = (_n(vals, 1) ?? 1).toInt();
          if (row < 1 || col < 1) {
            return const FormulaErrorValue('#VALUE!');
          }
          final int abs = (_n(vals, 2) ?? 1).toInt().clamp(1, 4);
          final bool a1 = vals.length < 4 || _truth(vals[3]);
          if (!a1) {
            return 'R${row}C$col';
          }
          final String letters = SmlCellRef(
            col - 1,
            row - 1,
          ).a1.replaceAll(RegExp(r'\d+'), '');
          final bool absRow = abs == 1 || abs == 2;
          final bool absCol = abs == 1 || abs == 3;
          final String sheet = vals.length > 4
              ? formulaString(vals[4]).trim()
              : '';
          final String cell =
              '${absCol ? '\$' : ''}$letters${absRow ? '\$' : ''}$row';
          if (sheet.isEmpty) {
            return cell;
          }
          final String quoted = sheet.contains(' ') || sheet.contains("'")
              ? "'${sheet.replaceAll("'", "''")}'"
              : sheet;
          return '$quoted!$cell';
        }
      case 'CELL':
        {
          final String info = formulaString(
            vals.isEmpty ? null : vals[0],
          ).toLowerCase();
          SmlCellRef ref = ctx.origin;
          if (args.length > 1 && _isExternal(args[1], ctx)) {
            throw UnsupportedError('CELL metadata for external references');
          }
          if (args.length > 1 && args[1] is CellNode) {
            ref = (args[1] as CellNode).ref;
          } else if (args.length > 1 && args[1] is RangeNode) {
            ref = (args[1] as RangeNode).range.start;
          }
          return switch (info) {
            'address' => ref.a1.replaceFirstMapped(
              RegExp(r'^([A-Z]+)'),
              (column) => '\$${column[1]}\$',
            ),
            'col' || 'column' => (ref.col + 1).toDouble(),
            'row' => (ref.row + 1).toDouble(),
            'contents' =>
              args.length > 1 ? vals[1] : ctx.sheet.cellOrNull(ref)?.value,
            // The engine consumes workbook bytes without a file location.
            // Preserve any imported path result when recalculating.
            'filename' || 'dateiname' => const FormulaErrorValue(
              '#VALUE!',
              isUnsupported: true,
            ),
            'type' => () {
              final Object? v = args.length > 1
                  ? vals[1]
                  : ctx.sheet.cellOrNull(ref)?.value;
              if (v == null || v == '') {
                return 'b';
              }
              if (v is String) {
                return 'l';
              }
              return 'v';
            }(),
            _ => const FormulaErrorValue('#N/A'),
          };
        }
      case 'INFO':
        {
          final String type = formulaString(
            vals.isEmpty ? null : vals[0],
          ).toLowerCase();
          return switch (type) {
            'directory' => '',
            'numfile' => 1.0,
            'origin' => r'$A:$A$1',
            'osversion' => 'Quds',
            'recalc' => 'Automatic',
            'release' => 'QudsOffice',
            'system' => 'pcdos',
            'memavail' || 'memused' || 'totmem' => 0.0,
            _ => const FormulaErrorValue('#N/A'),
          };
        }
      case 'FIXED':
        {
          final double n = _n(vals, 0) ?? 0;
          final int decimals = (_n(vals, 1) ?? 2).toInt().clamp(0, 15);
          final bool noCommas = vals.length > 2 && _truth(vals[2]);
          var text = n.toStringAsFixed(decimals);
          if (!noCommas) {
            text = _withThousands(text);
          }
          return text;
        }
      case 'DOLLAR':
      case 'RMB':
      case 'YEN':
        {
          final amount = _n(vals, 0) ?? 0;
          final int decimals = (_n(vals, 1) ?? 2).toInt().clamp(0, 15);
          final symbol = n == 'DOLLAR' ? r'$' : '¥';
          final body = _withThousands(amount.abs().toStringAsFixed(decimals));
          return amount < 0 ? '-$symbol$body' : '$symbol$body';
        }
      case 'ASC':
      case 'PHONETIC':
        return formulaString(vals.isEmpty ? null : vals[0]);
      case 'BAHTTEXT':
        // Limited stub: numeric Thai baht wording is out of scope.
        final double n = _n(vals, 0) ?? 0;
        return n.toStringAsFixed(2);
      case 'N':
        return asFormulaNumber(vals[0]) ?? 0;
      case 'TEXTJOIN':
        final String delim = formulaString(vals[0]);
        final bool skip = _truth(vals.length > 1 ? vals[1] : true);
        final Iterable<Object?> rest = flattenValues(vals.skip(2).toList());
        return rest
            .where((Object? v) => !skip || (v != null && v != ''))
            .map(formulaString)
            .join(delim);
      case 'ROWS':
        if (vals.firstOrNull case FormulaSpill(:final rows)) return rows.length;
        return args.isNotEmpty && args[0] is RangeNode
            ? ((args[0] as RangeNode).range.end.row -
                          (args[0] as RangeNode).range.start.row)
                      .abs() +
                  1
            : 1;
      case 'COLUMNS':
        if (vals.firstOrNull case FormulaSpill(:final rows)) {
          return rows.first.length;
        }
        return args.isNotEmpty && args[0] is RangeNode
            ? ((args[0] as RangeNode).range.end.col -
                          (args[0] as RangeNode).range.start.col)
                      .abs() +
                  1
            : 1;
      case 'ISBLANK':
        return vals[0] == null;
      case 'ISERROR':
        return _isErr(vals[0], ctx);
      case 'ISERR':
        return _isErr(vals[0], ctx) && formulaString(vals[0]) != '#N/A';
      case 'ISNA':
        return (_isErr(vals[0], ctx) && formulaString(vals[0]) == '#N/A');
      case 'ISTEXT':
        return vals[0] is String;
      case 'ISNUMBER':
        return vals[0] is num;
      case 'ISLOGICAL':
        return vals[0] is bool;
      case 'ISNONTEXT':
        return vals[0] is! String;
      case 'NA':
        return const FormulaErrorValue('#N/A');
      case 'TYPE':
        final Object? t = vals[0];
        if (t is num) return 1;
        if (t is String) return 2;
        if (t is bool) return 4;
        if (_isErr(t, ctx)) return 16;
        return 64;
      case 'DATE':
        final year = _n(vals, 0)?.toInt();
        final month = _n(vals, 1)?.toInt();
        final day = _n(vals, 2)?.toInt();
        if (year == null || month == null || day == null || year < 0) {
          return const FormulaErrorValue('#NUM!');
        }
        final adjustedYear = year < 1900 ? year + 1900 : year;
        final use1904 = ctx.workbook.uses1904Dates;
        if (!use1904 && adjustedYear == 1900 && month == 2 && day == 29) {
          return 60.0;
        }
        return _dateSerial(DateTime.utc(adjustedYear, month, day), use1904);
      case 'TODAY':
      case 'NOW':
        final now = DateTime.now();
        final localClock = DateTime.utc(
          now.year,
          now.month,
          now.day,
          now.hour,
          now.minute,
          now.second,
          now.millisecond,
        );
        final serial = _dateSerial(localClock, ctx.workbook.uses1904Dates);
        return n == 'TODAY' ? serial.floorToDouble() : serial;
      case 'YEAR':
      case 'MONTH':
      case 'DAY':
      case 'HOUR':
      case 'MINUTE':
      case 'SECOND':
      case 'WEEKDAY':
        return _datePart(n, vals, ctx.workbook.uses1904Dates);
      case 'PV':
      case 'FV':
      case 'PMT':
        return _annuity(n, vals);
      case 'NPV':
        return _npv(args, vals, ctx);
      case 'SIN':
        return math.sin(_n1(vals) ?? 0);
      case 'COS':
        return math.cos(_n1(vals) ?? 0);
      case 'TAN':
        return math.tan(_n1(vals) ?? 0);
      case 'TEXT':
        return _textFmt(
          vals,
          ctx.workbook.uses1904Dates,
          ctx.workbook.formulaLocale ?? Intl.getCurrentLocale(),
        );
      case 'INDIRECT':
        return _indirect(ctx, vals);
      case 'EDATE':
        return _edate(vals, ctx.workbook.uses1904Dates);
      case 'EOMONTH':
        return _eomonth(vals, ctx.workbook.uses1904Dates);
      case 'NETWORKDAYS':
        return _networkdays(vals, ctx.workbook.uses1904Dates);
      case 'SEQUENCE':
        return _sequence(vals);
      default:
        // Aliases that share an implementation.
        if (_aliases.containsKey(n)) {
          return call(_aliases[n]!, args, ctx);
        }
        return const FormulaErrorValue('#NAME?', isUnsupported: true);
    }
  }

  static List<Object?> _cellArguments(
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    if (args.isEmpty) return const [];
    final info = args.first.eval(ctx);
    final locationOnly = switch (formulaString(info).toLowerCase()) {
      'address' ||
      'row' ||
      'col' ||
      'column' ||
      'filename' ||
      'dateiname' => true,
      _ => false,
    };
    return [
      info,
      // Location metadata refers to the address itself. Reading its current
      // value would manufacture a cycle when a formula names its own cell.
      for (final (index, arg) in args.indexed.skip(1))
        if (index == 1 && locationOnly && (arg is CellNode || arg is RangeNode))
          null
        else
          arg.eval(ctx),
    ];
  }

  /// True when syntax can produce a spill before dependent cells are read.
  static bool mayUseArrays(FormulaNode node) =>
      maySpill(node) || _FormulaLifting.mayLift(node);

  /// Whether [node] can give several values in every kind of formula.
  static bool maySpill(FormulaNode node) => switch (node) {
    LiteralNode(value: FormulaSpill()) || LambdaInvocationNode() => true,
    CallNode(:final name, :final args) =>
      const {
            ..._BatchArrays.functions,
            ..._BatchMatrix.spillFunctions,
            ..._BatchModels.spillFunctions,
            ..._BatchModern.spillFunctions,
            'ANCHORARRAY',
            'FILTER',
            'INDEX',
            'SEQUENCE',
            'SORT',
            'TEXTSPLIT',
            'TRANSPOSE',
            'UNIQUE',
            'XLOOKUP',
          }.contains(stripFutureFunctionPrefix(name)) ||
          _BatchUtility.maySpill(stripFutureFunctionPrefix(name), args) ||
          _arrayParameterMaySpill(stripFutureFunctionPrefix(name), args) ||
          _BatchLegacy.maySpill(stripFutureFunctionPrefix(name), args) ||
          _BatchFinance.maySpill(stripFutureFunctionPrefix(name), args) ||
          (const {'IF', 'IFNA', 'IFERROR', 'LET'}.contains(name) &&
              args.any(maySpill)),
    _ => false,
  };

  static bool _arrayParameterMaySpill(String function, List<FormulaNode> args) {
    bool isArray(FormulaNode parameter) =>
        parameter is RangeNode ||
        parameter is ExternalRangeNode ||
        parameter is NamedRangeNode ||
        maySpill(parameter);
    if (_BatchLegacyInference.functions.contains(function)) {
      return _BatchLegacyInference.spillOperands(function, args).any(isArray);
    }
    if (function == 'T.TEST') return args.skip(2).any(isArray);
    if (function == 'Z.TEST') return args.skip(1).any(isArray);
    if (const {'F.DIST', 'F.DIST.RT', 'F.INV'}.contains(function)) {
      return args.any(isArray);
    }
    if (function != 'CHISQ.TEST' &&
        _BatchHypothesis.functions.contains(function)) {
      return args.any(isArray);
    }
    if (function == 'VALUETOTEXT') {
      return args.isNotEmpty && isArray(args.first);
    }
    if (_BatchUnits.functions.contains(function)) {
      return function != 'AREAS' && args.any(isArray);
    }
    if (_BatchBonds.functions.contains(function)) return args.any(isArray);
    if (_BatchComplex.functions.contains(function) &&
        !_BatchComplex.aggregates.contains(function)) {
      return args.any(isArray);
    }
    if (_BatchSpecial.functions.contains(function) &&
        !_BatchSpecial.aggregates.contains(function)) {
      return args.any(isArray);
    }
    if (function == 'STANDARDIZE' ||
        _BatchDistributions.functions.contains(function) ||
        _BatchEngineering.functions.contains(function) ||
        _BatchSecurities.functions.contains(function) ||
        _BatchProbability.functions.contains(function)) {
      return args.any(isArray);
    }
    final index = switch (function) {
      'ERROR.TYPE' ||
      'FORECAST' ||
      'FORECAST.LINEAR' ||
      'RANK.EQ' ||
      'RANK.AVG' => 0,
      'LARGE' ||
      'SMALL' ||
      'PERCENTILE.INC' ||
      'PERCENTILE.EXC' ||
      'QUARTILE.INC' ||
      'QUARTILE.EXC' ||
      'TRIMMEAN' => 1,
      _ when _BatchTrig.functions.contains(function) => 0,
      _ => -1,
    };
    if (index < 0 || index >= args.length) return false;
    return isArray(args[index]);
  }

  /// Drops the `_xlfn.` / `_xlws.` prefixes Excel stores on functions added
  /// after Excel 2007 (`_xlfn.CONCAT`, `_xlfn._xlws.FILTER`). The formula text
  /// keeps them, so files round-trip unchanged.
  static String stripFutureFunctionPrefix(String name) {
    var n = name;
    for (final String prefix in const <String>['_XLFN.', '_XLWS.']) {
      if (n.toUpperCase().startsWith(prefix)) {
        n = n.substring(prefix.length);
      }
    }
    return n;
  }

  /// Only aliases with matching semantics belong here. A function that needs
  /// criteria, timing, basis, mode or array-spill semantics must not be routed
  /// to a simpler function: Excel-compatible-looking but wrong numbers are
  /// worse than an explicit `#NAME?`.
  static const Map<String, String> _aliases = <String, String>{
    'COUNTA': 'COUNTA',
    'COUNTBLANK': 'COUNTBLANK',
    'STDEV.S': 'STDEV',
    'STDEV.P': 'STDEVP',
    'VAR.S': 'VAR',
    'VAR.P': 'VARP',
    'ROUNDUP': 'ROUNDUP',
    'ROUNDDOWN': 'ROUNDDOWN',
    'UNICHAR': 'UNICHAR',
    'UNICODE': 'UNICODE',
    'FINDB': 'FIND',
    'LEFTB': 'LEFT',
    'RIGHTB': 'RIGHT',
    'MIDB': 'MID',
    'LENB': 'LEN',
    'REPLACEB': 'REPLACE',
    'SEARCHB': 'SEARCH',
  };

  /// The numbers in [values]. Texts and logical values count only where they
  /// are written in the formula, not in cells.
  static Object _numbers(
    List<FormulaNode> args,
    List<Object?> values,
    FormulaContext ctx,
  ) {
    final numbers = <double>[];
    for (final (i, value) in values.indexed) {
      if (value is List ||
          value is FormulaSpill ||
          _isReferenceArgument(args[i], ctx)) {
        numbers.addAll(
          flattenValues(value).whereType<num>().map((n) => n.toDouble()),
        );
      } else {
        final number = value is String
            ? ctx.textNumber(value)
            : asFormulaNumber(value) ?? 0;
        if (number == null) return ctx.error('#VALUE!');
        numbers.add(number.toDouble());
      }
    }
    return numbers;
  }

  static Object _numericAggregate(
    String operation,
    List<FormulaNode> args,
    List<Object?> values,
    FormulaContext ctx,
  ) {
    var count = 0;
    double? result;
    void add(num value) {
      count++;
      final number = value.toDouble();
      result = switch (operation) {
        'MIN' => math.min(result ?? number, number),
        'MAX' => math.max(result ?? number, number),
        'COUNT' => null,
        _ => (result ?? 0.0) + number,
      };
    }

    for (var i = 0; i < values.length; i++) {
      final value = values[i];
      if (value is List ||
          value is FormulaSpill ||
          _isReferenceArgument(args[i], ctx)) {
        for (final number in flattenValues(value).whereType<num>()) {
          add(number);
        }
        continue;
      }
      final number = asFormulaNumber(value);
      if (number != null) {
        add(number);
      } else if (value is String && operation != 'COUNT') {
        return ctx.error('#VALUE!');
      }
    }
    return switch (operation) {
      'AVERAGE' when count == 0 => ctx.error('#DIV/0!'),
      'AVERAGE' => result! / count,
      'COUNT' => count.toDouble(),
      _ => result ?? 0.0,
    };
  }

  static Object? _subtotal(List<FormulaNode> args, FormulaContext ctx) {
    final invalid = ctx.error('#VALUE!');
    if (args.length < 2 || args.length > 255) return invalid;
    final selector = args.first.eval(ctx);
    if (selector is FormulaErrorValue) return selector;
    if (selector is List || selector is FormulaSpill) return invalid;
    final number = asFormulaNumber(selector);
    if (number == null || !number.isFinite) return invalid;
    final function = number.truncate();
    final ignoreHidden = function >= 101 && function <= 111;
    final operation = ignoreHidden ? function - 100 : function;
    if (operation < 1 || operation > 11) return invalid;

    final numbers = <double>[];
    var occupied = 0;
    FormulaErrorValue? firstError;
    for (final arg in args.skip(1)) {
      final reference = _subtotalReference(ctx, arg);
      if (reference is FormulaErrorValue) return reference;
      if (reference is! ({SmlRange range, SmlWorksheet sheet})) {
        if (arg case LiteralNode(value: final FormulaErrorValue error)) {
          return error;
        }
        return invalid;
      }
      final (range: range, sheet: sheet) = reference;
      final refs = range.isSingleCell
          ? [range.start]
          : ctx.storedCellsInRowOrder(sheet, range);
      final filters = [?sheet.autoFilter, ...sheet.importedTableFilters];
      // Excel treats saved hidden flags anywhere on a worksheet in filter mode
      // as filtered, including rows outside the AutoFilter rectangle.
      final excludeHiddenRows = ignoreHidden || sheet.retainsImportedFilterMode;
      int? lastRow;
      var skipRow = false;
      for (final ref in refs) {
        if (_containsSubtotal(sheet.cellOrNull(ref)?.formula)) continue;
        if (ref.row != lastRow) {
          lastRow = ref.row;
          skipRow = excludeHiddenRows && sheet.isRowHidden(ref.row);
          if (!skipRow) {
            var unknownVisibility = false;
            for (final filter in filters) {
              final filtered = filter.isRowExcludedFromSubtotal(sheet, ref.row);
              if (filtered == true) {
                skipRow = true;
                break;
              }
              unknownVisibility |= filtered == null;
            }
            if (unknownVisibility && !skipRow) {
              return ctx.error('#VALUE!', unsupported: true);
            }
          }
        }
        if (skipRow) continue;
        final value = ctx.valueOf(ref, onSheet: sheet);
        if (value is FormulaErrorValue) {
          if (value.isUnsupported) return value;
          firstError ??= value;
        }
        if (value != null) occupied++;
        if (value is num) numbers.add(value.toDouble());
      }
    }
    if (operation == 2) return numbers.length;
    if (operation == 3) return occupied;
    if (firstError != null) return firstError;
    if (numbers.isEmpty) {
      return operation == 4 ||
              operation == 5 ||
              operation == 6 ||
              operation == 9
          ? 0
          : ctx.error('#DIV/0!');
    }
    return switch (operation) {
      1 => numbers.reduce((a, b) => a + b) / numbers.length,
      4 => numbers.reduce(math.max),
      5 => numbers.reduce(math.min),
      6 => numbers.reduce((a, b) => a * b),
      7 || 8 => _statistic(operation == 7 ? 'STDEV' : 'STDEVP', numbers),
      9 => numbers.reduce((a, b) => a + b),
      _ => _statistic(operation == 10 ? 'VAR' : 'VARP', numbers),
    };
  }

  static Object? _subtotalReference(FormulaContext ctx, FormulaNode arg) {
    if (arg case CallNode(:final name, :final args)) {
      final target = switch (stripFutureFunctionPrefix(name.toUpperCase())) {
        'OFFSET' => _offsetTarget(ctx, args),
        'INDIRECT' => _indirectTarget(ctx, [
          for (final value in args) value.eval(ctx),
        ], allowWholeAxis: true),
        _ => arg,
      };
      if (target is FormulaErrorValue) return target;
      return _conditionalRange(ctx, target as FormulaNode);
    }
    return _conditionalRange(ctx, arg);
  }

  static bool _containsSubtotal(String? formula) {
    if (formula == null || !formula.toUpperCase().contains('SUBTOTAL')) {
      return false;
    }
    final tokens = FormulaLexer(formula).tokenize();
    return tokens.indexed.any(
      (entry) =>
          entry.$2.kind == FormulaTokenKind.name &&
          stripFutureFunctionPrefix(entry.$2.lexeme.toUpperCase()) ==
              'SUBTOTAL' &&
          tokens[entry.$1 + 1].kind == FormulaTokenKind.lparen,
    );
  }

  static bool _isExternal(FormulaNode? node, FormulaContext ctx) =>
      node is ExternalReferenceNode ||
      node is NamedRangeNode && node.externalTarget(ctx) != null;

  static bool _isReferenceArgument(FormulaNode node, FormulaContext ctx) {
    switch (node) {
      case CellNode() ||
          ExternalReferenceNode() ||
          RangeNode() ||
          WholeAxisRangeNode():
        return true;
      case NamedRangeNode(:final name, :final sheetName):
        if (sheetName == null) {
          if (ctx.lets.containsKey(name.toUpperCase())) return false;
          if (SmlTable.resolveRef(ctx.sheet, name) != null) return true;
        }
        return node.resolve(ctx.workbook, ctx.sheet) is SmlNamedRange;
      case CallNode(:final name, :final args):
        return switch (stripFutureFunctionPrefix(name.toUpperCase())) {
          'OFFSET' || 'INDIRECT' => true,
          'INDEX' => args.isNotEmpty && _isReferenceArgument(args.first, ctx),
          _ => false,
        };
      default:
        return false;
    }
  }

  static Object _countBlank(
    List<FormulaNode> args,
    List<Object?> values,
    FormulaContext ctx,
  ) {
    if (args.length != 1) return ctx.error('#VALUE!');
    final arg = args.single;
    final value = values.single;
    if (arg case WholeAxisRangeNode(:final range)) {
      if (value is FormulaErrorValue) return value;
      // Only occupied cells reduce the range's implicit blank count.
      final occupied = (value as List)
          .where((v) => v != null && v != '')
          .length;
      return (range.cellCount - occupied).toDouble();
    }
    if (value is! List && !_isReferenceArgument(arg, ctx)) {
      return ctx.error('#VALUE!');
    }
    return flattenValues(
      value,
    ).where((v) => v == null || v == '').length.toDouble();
  }

  static double? _n1(List<Object?> vals) =>
      vals.isEmpty ? null : asFormulaNumber(vals[0]);

  static double? _n(List<Object?> vals, int i) =>
      i < vals.length ? asFormulaNumber(vals[i]) : null;

  static bool? _logicalScalar(Object? value) {
    if (value == null) return false;
    if (value is bool) return value;
    if (value is num) return value.isFinite ? value != 0 : null;
    if (value is String) {
      if (value.toUpperCase() == 'TRUE') return true;
      if (value.toUpperCase() == 'FALSE') return false;
    }
    return null;
  }

  static bool _truth(Object? v) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) return v.isNotEmpty && v != 'FALSE';
    return v != null;
  }

  static String _withThousands(String fixed) {
    final bool neg = fixed.startsWith('-');
    final String raw = neg ? fixed.substring(1) : fixed;
    final List<String> parts = raw.split('.');
    final String intPart = parts[0];
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < intPart.length; i++) {
      if (i > 0 && (intPart.length - i) % 3 == 0) {
        out.write(',');
      }
      out.write(intPart[i]);
    }
    final String body = parts.length > 1 ? '$out.${parts[1]}' : '$out';
    return neg ? '-$body' : body;
  }

  /// startsWith API.
  static bool _isErr(Object? v, FormulaContext ctx) =>
      v is FormulaErrorValue ||
      (!ctx.tracksErrorTypes && v is String && v.startsWith('#'));

  static final _numberWhitespace = RegExp(r'\s');
  static final _numberText = RegExp(
    r'^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$',
  );

  static Object _numberValue(
    List<Object?> args,
    bool use1904,
    String localeName,
  ) {
    const invalid = FormulaErrorValue('#VALUE!');
    if (args.isEmpty || args.length > 3) return invalid;
    if (args.any((arg) => arg is List || arg is FormulaSpill)) {
      return const FormulaErrorValue('#VALUE!', isUnsupported: true);
    }
    final locale =
        Intl.verifiedLocale(
          localeName,
          NumberFormat.localeExists,
          onFailure: (_) => 'en_US',
        ) ??
        'en_US';
    final separators = NumberFormat.decimalPattern(locale).symbols;
    String firstCharacter(int index, String fallback) {
      final value = index < args.length ? args[index] : null;
      if (value == null) return fallback;
      final text = formulaString(value);
      return text.isEmpty ? '' : String.fromCharCode(text.runes.first);
    }

    final decimal = firstCharacter(1, separators.DECIMAL_SEP);
    final group = firstCharacter(2, separators.GROUP_SEP);
    if (decimal.isEmpty || group.isEmpty || decimal == group) return invalid;
    final value = args.first;
    if (value is num) return value;

    final raw = formulaString(value);
    var text = raw.replaceAll(_numberWhitespace, '');
    var percentEnd = text.length;
    while (percentEnd > 0 && text.codeUnitAt(percentEnd - 1) == 0x25) {
      percentEnd--;
    }
    final percentCount = text.length - percentEnd;
    text = text.substring(0, percentEnd);
    if (text.isEmpty) return 0.0;

    final result =
        _parseExplicitNumber(text, decimal, group) ??
        _parseRegionalNumber(
          text,
          separators.DECIMAL_SEP,
          separators.GROUP_SEP,
        ) ??
        _numberValueDate(raw, percentCount, locale, group, use1904);
    if (result == null || !result.isFinite) return invalid;
    // Scale in chunks so a long percent suffix cannot overflow its divisor.
    var scaled = result;
    var remaining = percentCount;
    while (remaining > 0 && scaled != 0) {
      final count = math.min(remaining, 100);
      scaled /= math.pow(100, count);
      remaining -= count;
    }
    return scaled;
  }

  static double? _parseExplicitNumber(
    String text,
    String decimal,
    String group,
  ) {
    final parts = text.split(decimal);
    if (parts.length > 2 || (parts.length == 2 && parts.last.contains(group))) {
      return null;
    }
    final whole = parts.first.replaceAll(group, '');
    if (decimal != '.' &&
        (whole.contains('.') ||
            (parts.length == 2 && parts.last.contains('.')))) {
      return null;
    }
    final number = parts.length == 1 ? whole : '$whole.${parts.last}';
    return _numberText.hasMatch(number) ? double.tryParse(number) : null;
  }

  static double? _parseRegionalNumber(
    String text,
    String decimal,
    String group,
  ) {
    // Apply the ordinary regional grouping only to explicitly grouped numbers.
    // In particular, a short German 1.2 may be a calendar date instead.
    final d = RegExp.escape(decimal);
    final g = RegExp.escape(group);
    if (!RegExp(
      '^[+-]?[0-9]{1,3}(?:(?:$g[0-9]{3})+|$g[0-9]{4})(?:$d[0-9]+)?(?:[eE][+-]?[0-9]+)?\$',
    ).hasMatch(text)) {
      return null;
    }
    return _parseExplicitNumber(text, decimal, group);
  }

  static double? _numberValueDate(
    String raw,
    int percentCount,
    String locale,
    String group,
    bool use1904,
  ) {
    final dateText = percentCount == 0
        ? raw
        : raw.replaceFirst(RegExp(r'(?:%\s*)+$'), '');
    final parsed = parseFormulaDateInput(
      dateText.replaceAll(group, ''),
      locale,
    );
    if (parsed == null) return null;
    if (parsed.time != null) return parsed.time;
    final date = parsed.date!;
    if (parsed.fictitiousLeapDay) return use1904 ? null : 60;
    final serial = _dateSerial(date, use1904);
    return serial < 0 ? null : serial;
  }

  static Object _findText(List<Object?> args, {required bool wildcard}) {
    const invalid = FormulaErrorValue('#VALUE!');
    if (args.length < 2 || args.length > 3) return invalid;
    final needle = formulaString(args[0]);
    final text = formulaString(args[1]);
    final position = args.length == 3 ? _n(args, 2)?.toInt() : 1;
    // FIND can match the empty string just beyond the final character.
    final maxPosition = text.length + (wildcard ? 0 : 1);
    if (position == null || position <= 0 || position > maxPosition) {
      return invalid;
    }
    final start = position - 1;
    final at = wildcard
        ? _searchWildcard(needle, text, start)
        : text.indexOf(needle, start);
    return at < 0 ? invalid : (at + 1).toDouble();
  }

  static int _searchWildcard(String pattern, String text, int start) {
    // Split on unescaped stars. Each remaining segment has a fixed length,
    // so choosing its earliest match avoids backtracking across stars.
    final segments = <String>[];
    final segment = StringBuffer();
    final chars = pattern.runes.toList();
    for (var i = 0; i < chars.length; i++) {
      final char = chars[i];
      if (char == 0x2a) {
        segments.add(segment.toString());
        segment.clear();
      } else if (char == 0x3f) {
        segment.write('.');
      } else if (char == 0x7e) {
        if (i + 1 < chars.length) {
          segment.write(RegExp.escape(String.fromCharCode(chars[++i])));
        }
      } else {
        segment.write(RegExp.escape(String.fromCharCode(char)));
      }
    }
    segments.add(segment.toString());

    var offset = start;
    var first = start;
    for (var i = 0; i < segments.length; i++) {
      if (segments[i].isEmpty) continue;
      final regexp = RegExp(segments[i], caseSensitive: false, dotAll: true);
      final match = regexp.allMatches(text, offset).firstOrNull;
      if (match == null) return -1;
      if (i == 0) first = match.start;
      offset = match.end;
    }
    return first;
  }

  static Object _substitute(List<Object?> args) {
    const invalid = FormulaErrorValue('#VALUE!');
    if (args.length < 3 || args.length > 4) return invalid;
    final text = formulaString(args[0]);
    final previous = formulaString(args[1]);
    final replacement = formulaString(args[2]);
    if (args.length == 3) {
      return previous.isEmpty ? text : text.replaceAll(previous, replacement);
    }
    final instance = args[3] is bool ? null : _n(args, 3)?.toInt();
    if (instance == null || instance < 1) return invalid;
    if (previous.isEmpty) return text;

    var count = 0;
    for (final match in previous.allMatches(text)) {
      if (++count == instance) {
        return text.replaceRange(match.start, match.end, replacement);
      }
    }
    return text;
  }

  static int _clamp(int v, int max) => v < 0 ? 0 : (v > max ? max : v);

  static final _letters = RegExp(r'\p{L}[\p{L}\p{M}]*', unicode: true);

  static String _cap(String w) =>
      w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1).toLowerCase()}';

  // Decimal precision is deliberately bounded to the finite double scale.
  // Validate before integer conversion or scaling; a formula may supply the
  // digit count through a referenced cell, not just a literal argument.
  static Object _rounded(double x, double requestedDigits, int direction) {
    if (x == 0) return 0.0;
    if (!x.isFinite ||
        !requestedDigits.isFinite ||
        requestedDigits.abs() >= 309) {
      return const FormulaErrorValue('#NUM!');
    }
    final digits = requestedDigits.truncate();
    // Finer digits than a number has change nothing.
    if (digits > 15 && x.abs() * math.pow(10.0, digits - 15) >= 1) return x;
    final size = double.parse(
      roundedDecimal(x.abs(), digits, direction: direction),
    );
    final result = x < 0 ? -size : size;
    return result.isFinite ? result : const FormulaErrorValue('#NUM!');
  }

  /// The multiple of [unit] next to [x]. A negative [unit] changes the
  /// direction, as the result is then counted from zero.
  static Object _toMultiple(double x, double unit, bool up) {
    if (x == 0) return 0.0;
    if (unit == 0) {
      return up ? 0.0 : const FormulaErrorValue('#DIV/0!');
    }
    if (x > 0 && unit < 0) return const FormulaErrorValue('#NUM!');
    final count = x / unit;
    // 0.3 / 0.1 is a little less than 3 in the computer.
    final near = count.roundToDouble();
    final whole = (count - near).abs() < 1e-14 * near.abs()
        ? near
        : up
        ? count.ceilToDouble()
        : count.floorToDouble();
    return whole * unit;
  }

  /// The next even or odd number away from zero.
  static double _evenOdd(double x, bool even) {
    var size = x.abs().ceil();
    if (size.isEven != even) size++;
    return x < 0 ? -size.toDouble() : size.toDouble();
  }

  static Object _fact(double x) {
    final n = x.truncate();
    if (n < 0 || n > 170) return const FormulaErrorValue('#NUM!');
    var r = 1.0;
    for (var i = 2; i <= n; i++) {
      r *= i;
    }
    return r;
  }

  static int _gcd(List<int> xs) {
    var g = xs.isEmpty ? 0 : xs.first.abs();
    for (final int x in xs) {
      var a = g;
      var b = x.abs();
      while (b != 0) {
        final int t = a % b;
        a = b;
        b = t;
      }
      g = a;
    }
    return g;
  }

  static int _lcm(List<int> xs) {
    var l = 1;
    for (final int x in xs) {
      if (x == 0) return 0;
      l = (l ~/ _gcd(<int>[l, x.abs()])) * x.abs();
    }
    return l;
  }

  static Object _sumproduct(List<Object?> vals, FormulaContext ctx) {
    if (vals.isEmpty) return ctx.error('#VALUE!');
    final arrays = vals.map(_arrayRows).toList();
    final height = arrays.first.length;
    final width = arrays.first.firstOrNull?.length ?? 0;
    if (arrays.any(
      (rows) => rows.length != height || rows.first.length != width,
    )) {
      return ctx.error('#VALUE!');
    }
    var sum = 0.0;
    for (var row = 0; row < height; row++) {
      for (var column = 0; column < width; column++) {
        var product = 1.0;
        for (final rows in arrays) {
          // Texts, logical values and blank cells count as zero.
          final value = rows[row][column];
          product *= value is num ? value : 0;
        }
        sum += product;
      }
    }
    return sum;
  }

  static Object? _statistic(String name, List<double> n) {
    if (name == 'PRODUCT') {
      return n.isEmpty ? 0.0 : n.fold<double>(1, (p, x) => p * x);
    }
    if (name == 'SUMSQ') return n.fold<double>(0, (sum, x) => sum + x * x);
    if (name == 'MEDIAN' || name == 'AVEDEV') {
      if (n.isEmpty) return const FormulaErrorValue('#NUM!');
      if (name == 'AVEDEV') {
        final mean = n.reduce((a, b) => a + b) / n.length;
        return n.fold<double>(0, (sum, x) => sum + (x - mean).abs()) / n.length;
      }
      n.sort();
      final middle = n.length ~/ 2;
      return n.length.isOdd ? n[middle] : (n[middle - 1] + n[middle]) / 2;
    }
    final free = name.endsWith('P') ? n.length : n.length - 1;
    if (free < 1) return const FormulaErrorValue('#DIV/0!');
    final mean = n.reduce((a, b) => a + b) / n.length;
    final variance =
        n.fold<double>(0, (sum, x) => sum + (x - mean) * (x - mean)) / free;
    return name.startsWith('VAR') ? variance : _sqrt(variance);
  }

  static Object _mode(
    List<FormulaNode> args,
    List<Object?> values,
    FormulaContext ctx,
  ) {
    if (args.isEmpty || args.length > 255) return ctx.error('#VALUE!');
    final counts = <double, int>{};
    void add(num value) {
      counts.update(value.toDouble(), (count) => count + 1, ifAbsent: () => 1);
    }

    for (final (index, value) in values.indexed) {
      if (value is List ||
          value is FormulaSpill ||
          _isReferenceArgument(args[index], ctx)) {
        final items = flattenValues(value is FormulaSpill ? value.rows : value);
        for (final item in items) {
          if (item is FormulaErrorValue) return item;
          if (item is num) add(item);
        }
      } else {
        if (value is num) add(value);
        if (value is String && double.tryParse(value) == null) {
          return ctx.error('#VALUE!');
        }
      }
    }
    var largest = 1;
    Object mode = ctx.error('#N/A');
    for (final entry in counts.entries) {
      if (entry.value > largest) {
        mode = entry.key;
        largest = entry.value;
      }
    }
    return mode;
  }

  static Object? _conditionalSingle(
    FormulaContext ctx,
    List<FormulaNode> args, {
    required String operation,
  }) {
    const invalid = FormulaErrorValue('#VALUE!');
    final countOnly = operation == 'COUNTIF';
    if (args.length < 2 || args.length > (countOnly ? 2 : 3)) {
      return invalid;
    }
    final sparse = conditionalUsesSparseRanges(operation, args);
    final keys = _conditionalRange(ctx, args[0]);
    if (keys is FormulaErrorValue) return keys;
    if (keys is! ({SmlRange range, SmlWorksheet sheet})) return invalid;
    final criterion = args[1].eval(ctx);
    if (criterion is FormulaErrorValue) return criterion;
    if (criterion is List || criterion is FormulaSpill) {
      return const FormulaErrorValue('#VALUE!', isUnsupported: true);
    }
    final matches = _compileCriterion(criterion ?? 0);
    if (countOnly) {
      final implicitBlankMatches = sparse && matches(null);
      var count = implicitBlankMatches ? keys.range.cellCount : 0;
      final refs = sparse
          ? ctx.storedCellsIn(keys.sheet, keys.range)
          : keys.range.cells;
      for (final ref in refs) {
        final value = ctx.valueOf(ref, onSheet: keys.sheet);
        if (value is FormulaErrorValue && value.isUnsupported) return value;
        if (implicitBlankMatches) count--;
        if (matches(value)) count++;
      }
      return count.toDouble();
    }
    final nums = args.length == 3 ? _conditionalRange(ctx, args[2]) : keys;
    if (nums is FormulaErrorValue) return nums;
    if (nums is! ({SmlRange range, SmlWorksheet sheet})) return invalid;

    // Excel uses the criteria rectangle's dimensions and the numeric range's
    // top-left cell, clipping the resulting rectangle at the worksheet edge.
    final colShift = nums.range.minCol - keys.range.minCol;
    final rowShift = nums.range.minRow - keys.range.minRow;
    final start = SmlCellRef(nums.range.minCol, nums.range.minRow);
    if (!_validCell(start)) return const FormulaErrorValue('#REF!');
    final targets = SmlRange(
      start,
      SmlCellRef(
        math.min(16383, keys.range.maxCol + colShift),
        math.min(1048575, keys.range.maxRow + rowShift),
      ),
    );
    // An absent operand can neither add to a sum nor count in an average.
    final refs = sparse
        ? ctx.storedCellsInRowOrder(nums.sheet, targets)
        : targets.cells;
    var count = 0;
    var total = 0.0;
    for (final target in refs) {
      final value = ctx.valueOf(
        SmlCellRef(target.col - colShift, target.row - rowShift),
        onSheet: keys.sheet,
      );
      if (value is FormulaErrorValue && value.isUnsupported) return value;
      if (!matches(value)) continue;
      final operand = ctx.valueOf(target, onSheet: nums.sheet);
      if (operand is FormulaErrorValue) return operand;
      if (operand is num) {
        total += operand;
        count++;
      }
    }
    if (operation != 'AVERAGEIF') return total;
    return count == 0 ? const FormulaErrorValue('#DIV/0!') : total / count;
  }

  static Object? _conditionalAggregate(
    FormulaContext ctx,
    List<FormulaNode> args, {
    required String operation,
  }) {
    const invalid = FormulaErrorValue('#VALUE!');
    final countOnly = operation == 'COUNTIFS';
    final average = operation == 'AVERAGEIFS';
    final first = countOnly ? 0 : 1;
    final sparse = conditionalUsesSparseRanges(operation, args);
    final criteriaArgs = args.length - first;
    if (criteriaArgs < 2 || criteriaArgs > 254 || criteriaArgs.isOdd) {
      return invalid;
    }

    final ranges = <({SmlRange range, SmlWorksheet sheet})>[];
    final tests = <bool Function(Object?)>[];
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (conditionalRangeArgument(operation, i)) {
        final reference = _conditionalRange(ctx, arg);
        if (reference is FormulaErrorValue) return reference;
        if (reference is! ({SmlRange range, SmlWorksheet sheet})) {
          return invalid;
        }
        if (ranges.isNotEmpty) {
          final a = ranges.first.range;
          final b = reference.range;
          if (a.maxRow - a.minRow != b.maxRow - b.minRow ||
              a.maxCol - a.minCol != b.maxCol - b.minCol) {
            return invalid;
          }
        }
        ranges.add(reference);
      } else {
        final criterion = arg.eval(ctx);
        if (criterion is FormulaErrorValue && criterion.isUnsupported) {
          return criterion;
        }
        if (criterion is List || criterion is FormulaSpill) {
          // Array criteria can return spilled results. The scalar evaluator
          // must leave any saved result of that formula intact.
          return const FormulaErrorValue('#VALUE!', isUnsupported: true);
        }
        final criterionValue = criterion is FormulaErrorValue
            ? criterion.code
            : criterion;
        tests.add(_compileCriterion(criterionValue ?? 0));
      }
    }

    final shape = ranges.first.range;
    Object? valueAt(int index, int col, int row) {
      final ref = ranges[index];
      return ctx.valueOf(
        SmlCellRef(ref.range.minCol + col, ref.range.minRow + row),
        onSheet: ref.sheet,
      );
    }

    Object matchesAt(int col, int row) {
      for (var i = 0; i < tests.length; i++) {
        if (sparse) ctx.budget?.spendRange(1);
        final candidate = valueAt(first + i, col, row);
        if (candidate is FormulaErrorValue && candidate.isUnsupported) {
          return candidate;
        }
        if (!tests[i](candidate)) return false;
      }
      return true;
    }

    if (sparse && countOnly) {
      final width = shape.maxCol - shape.minCol + 1;
      final occupied = <int>{};
      for (final reference in ranges) {
        final range = reference.range;
        for (final ref in ctx.storedCellsIn(reference.sheet, range)) {
          // Ranges align by position within each rectangle, even across sheets.
          occupied.add(
            (ref.row - range.minRow) * width + ref.col - range.minCol,
          );
        }
      }
      final allBlanksMatch = tests.every((matches) => matches(null));
      var count = allBlanksMatch ? shape.cellCount - occupied.length : 0;
      for (final offset in occupied) {
        final match = matchesAt(offset % width, offset ~/ width);
        if (match is FormulaErrorValue) return match;
        if (match == true) count++;
      }
      return count.toDouble();
    }

    // Blank numeric operands do not affect these aggregates. Stored formulas
    // still need evaluation because they can yield numbers or errors.
    final refs = sparse
        ? ctx.storedCellsInRowOrder(ranges.first.sheet, shape)
        : shape.cells;
    var count = 0;
    double? aggregate;
    for (final ref in refs) {
      final col = ref.col - shape.minCol;
      final row = ref.row - shape.minRow;
      final match = matchesAt(col, row);
      if (match is FormulaErrorValue) return match;
      if (match != true) continue;
      if (countOnly) {
        count++;
        continue;
      }
      final candidate = ctx.valueOf(ref, onSheet: ranges.first.sheet);
      if (candidate is FormulaErrorValue) {
        return average && !candidate.isUnsupported
            ? const FormulaErrorValue('#DIV/0!')
            : candidate;
      }
      if (candidate is num) {
        final value = candidate.toDouble();
        aggregate = switch (operation) {
          'MINIFS' => math.min(aggregate ?? value, value),
          'MAXIFS' => math.max(aggregate ?? value, value),
          _ => (aggregate ?? 0.0) + value,
        };
        count++;
      }
    }
    if (countOnly) return count.toDouble();
    if (average) {
      return count == 0
          ? const FormulaErrorValue('#DIV/0!')
          : aggregate! / count;
    }
    return aggregate ?? 0.0;
  }

  static Object? _conditionalRange(FormulaContext ctx, FormulaNode node) {
    switch (node) {
      case RangeNode(:final range, :final sheetName):
      case WholeAxisRangeNode(:final range, :final sheetName):
        return _onWorksheet(ctx, range, sheetName);
      case CellNode(:final ref, :final sheetName):
        return _onWorksheet(ctx, SmlRange(ref, ref), sheetName);
      case ExternalReferenceNode():
        return const FormulaErrorValue('#VALUE!', isUnsupported: true);
      case NamedRangeNode(:final name, :final sheetName):
        if (sheetName == null) {
          if (ctx.lets.containsKey(name.toUpperCase())) {
            return const FormulaErrorValue('#VALUE!', isUnsupported: true);
          }
          final table = SmlTable.resolveRef(ctx.sheet, name);
          if (table != null) return (range: table, sheet: ctx.sheet);
        }
        final definition = node.resolve(ctx.workbook, ctx.sheet);
        if (definition is SmlNamedRange) {
          return _onWorksheet(ctx, definition.range, definition.sheetName);
        }
        if (ExternalRangeNode.fromDefinition(definition) != null) {
          return const FormulaErrorValue('#VALUE!', isUnsupported: true);
        }
        final value = node.eval(ctx);
        return value is FormulaErrorValue ? value : null;
      case CallNode():
        // Functions such as INDEX can produce Excel references. This
        // evaluator only exposes their values, so preserve the cached result.
        return const FormulaErrorValue('#VALUE!', isUnsupported: true);
      default:
        return null;
    }
  }

  static Object _onWorksheet(
    FormulaContext ctx,
    SmlRange range,
    String? sheetName,
  ) {
    final sheet = sheetName == null
        ? ctx.sheet
        : ctx.workbook.sheetByName(sheetName);
    return sheet == null
        ? const FormulaErrorValue('#REF!')
        : (range: range, sheet: sheet);
  }

  static final _criteriaOperator = RegExp(r'^(<>|>=|<=|=|>|<)');

  static bool Function(Object?) _compileCriterion(Object criterion) {
    var op = '=';
    var text = formulaString(criterion);
    final match = criterion is String
        ? _criteriaOperator.firstMatch(text)
        : null;
    if (match != null) {
      op = match.group(0)!;
      text = text.substring(match.end);
    }
    final lower = text.toLowerCase();
    final isEquality = op == '=' || op == '<>';
    final number = double.tryParse(text);
    final bool? logical = switch (lower) {
      'true' => true,
      'false' => false,
      _ => null,
    };
    bool ordered(int comparison) => switch (op) {
      '>' => comparison > 0,
      '>=' => comparison >= 0,
      '<' => comparison < 0,
      '<=' => comparison <= 0,
      _ => false,
    };

    if (number != null && number.isFinite) {
      if (op == '<>') {
        // Numeric equality and exclusion handle numeric text differently.
        return (value) => value is! num || value != number;
      }
      if (!isEquality) {
        return (value) => value is num && ordered(value.compareTo(number));
      }
      return (value) =>
          (op == '=') ==
          ((value is num
                  ? value
                  : value is String
                  ? double.tryParse(value)
                  : null) ==
              number);
    }
    if (logical != null && isEquality) {
      return (value) => (op == '=') == (value == logical);
    }
    if (isEquality) {
      if (text.isEmpty && match != null) {
        // Explicit operators distinguish an unused cell from empty text.
        return op == '=' ? (value) => value == null : (value) => value != null;
      }
      final wildcard = _criterionWildcard(lower);
      return (value) {
        final candidate = value is String
            ? value.toLowerCase()
            : value is FormulaErrorValue
            ? value.code.toLowerCase()
            : null;
        final matches = text.isEmpty
            ? value == null || value == ''
            : wildcard != null
            ? value is String && wildcard(candidate!)
            : candidate == lower;
        return (op == '=') == matches;
      };
    }
    return (value) =>
        value is String && ordered(compareOfficeText(value, lower));
  }

  static bool Function(String)? _criterionWildcard(String pattern) {
    if (!pattern.contains(RegExp(r'[?*~]'))) return null;
    const star = -1;
    const any = -2;
    final tokens = <int>[];
    final patternRunes = pattern.runes.toList();
    for (var i = 0; i < patternRunes.length; i++) {
      final rune = patternRunes[i];
      if (rune == 0x7e &&
          i + 1 < patternRunes.length &&
          const {0x7e, 0x2a, 0x3f}.contains(patternRunes[i + 1])) {
        tokens.add(patternRunes[++i]);
      } else {
        tokens.add(switch (rune) {
          0x2a => star,
          0x3f => any,
          _ => rune,
        });
      }
    }
    return (text) {
      final runes = text.runes.toList();
      var patternIndex = 0;
      var textIndex = 0;
      var lastStar = -1;
      var starEnd = 0;
      while (textIndex < runes.length) {
        final token = patternIndex < tokens.length
            ? tokens[patternIndex]
            : null;
        if (token == star) {
          lastStar = patternIndex++;
          starEnd = textIndex;
        } else if (token == any || token == runes[textIndex]) {
          patternIndex++;
          textIndex++;
        } else if (lastStar >= 0) {
          patternIndex = lastStar + 1;
          textIndex = ++starEnd;
        } else {
          return false;
        }
      }
      while (patternIndex < tokens.length && tokens[patternIndex] == star) {
        patternIndex++;
      }
      return patternIndex == tokens.length;
    };
  }

  static final _serialEpoch = DateTime.utc(1899, 12, 31);
  static final _serialEpoch1904 = DateTime.utc(1904);

  static DateTime? _date(Object? value, bool use1904) {
    if (value is DateTime) return value;
    final serial = asFormulaNumber(value);
    if (serial == null || !serial.isFinite || serial < 0 || serial > 2958465) {
      return null;
    }
    final epoch = use1904 ? _serialEpoch1904 : _serialEpoch;
    final days = use1904 || serial < 60 ? serial : serial - 1;
    return epoch.add(Duration(milliseconds: (days * 86400000).round()));
  }

  static double _dateSerial(DateTime date, bool use1904) {
    final epoch = use1904 ? _serialEpoch1904 : _serialEpoch;
    final serial = date.difference(epoch).inMilliseconds / 86400000;
    return use1904 || serial < 60 ? serial : serial + 1;
  }

  /// The number of [day], 0 for Sunday, in the way of counting [type].
  static Object _weekday(int day, int? type) => switch (type) {
    1 || 17 => day + 1,
    2 || 11 => (day + 6) % 7 + 1,
    3 => (day + 6) % 7,
    final int type when type >= 12 && type <= 16 => (day + 17 - type) % 7 + 1,
    _ => const FormulaErrorValue('#NUM!'),
  };

  static Object _datePart(String name, List<Object?> args, bool use1904) {
    final value = args.firstOrNull;
    if (value is num && const {'HOUR', 'MINUTE', 'SECOND'}.contains(name)) {
      if (value < 0) return const FormulaErrorValue('#NUM!');
      // Times are shown in whole seconds, and these are the parts of them.
      final seconds = ((value - value.floor()) * 86400).round() % 86400;
      return switch (name) {
        'HOUR' => seconds ~/ 3600,
        'MINUTE' => seconds ~/ 60 % 60,
        _ => seconds % 60,
      }.toDouble();
    }
    final date = _date(value ?? 0, use1904);
    if (date == null) return const FormulaErrorValue('#VALUE!');
    final serial = value is num
        ? value.floor()
        : value == null
        ? 0
        : null;
    final leapDay = !use1904 && serial == 60;
    final dayZero = !use1904 && serial == 0;
    return switch (name) {
      'YEAR' => dayZero ? 1900.0 : date.year.toDouble(),
      'MONTH' => dayZero ? 1.0 : date.month.toDouble(),
      'DAY' =>
        dayZero
            ? 0.0
            : leapDay
            ? 29.0
            : date.day.toDouble(),
      'HOUR' => date.hour.toDouble(),
      'MINUTE' => date.minute.toDouble(),
      'SECOND' => date.second.toDouble(),
      _ => _weekday(
        (date.weekday + (!use1904 && serial != null && serial < 60 ? 6 : 0)) %
            7,
        args.length < 2 ? 1 : _n(args, 1)?.truncate(),
      ),
    };
  }

  /// Payments of the same amount: [args] are the rate, their number, the
  /// payment or present value, the other value, and 1 if they are paid at the
  /// start of each period.
  static Object _annuity(String name, List<Object?> args) {
    final rate = _n(args, 0) ?? 0;
    final periods = _n(args, 1) ?? 0;
    final known = _n(args, 2) ?? 0;
    final other = _n(args, 3) ?? 0;
    final due = (_n(args, 4) ?? 0) != 0;
    final growth = _powNum(1 + rate, periods);
    // What payments of 1 grow to.
    final series = rate == 0
        ? periods
        : (growth - 1) / rate * (due ? 1 + rate : 1);
    if (name == 'PMT') {
      return series == 0
          ? const FormulaErrorValue('#NUM!')
          : -(known * growth + other) / series;
    }
    return name == 'FV'
        ? -(other * growth + known * series)
        : -(other + known * series) / growth;
  }

  static Object? _npv(
    List<FormulaNode> args,
    List<Object?> vals,
    FormulaContext ctx,
  ) {
    final double rate = _n(vals, 0) ?? 0;
    var s = 0.0;
    final numbers = _numbers(args.skip(1).toList(), vals.skip(1).toList(), ctx);
    if (numbers is! List<double>) return numbers;
    final cfs = numbers;
    for (int i = 0; i < cfs.length; i++) {
      s += cfs[i] / _powNum(1 + rate, i + 1);
    }
    return s;
  }

  static double _sqrt(double x) {
    if (x <= 0) return 0;
    var g = x;
    for (int i = 0; i < 20; i++) {
      g = 0.5 * (g + x / g);
    }
    return g;
  }

  /// The logarithm to a base, exact for its powers: that of 1000 to the base 10
  /// is 3, not 2.9999999999999996.
  static double _log(double x, double base) {
    final value = _ln(x) / _ln(base);
    if (!value.isFinite) return value;
    final whole = value.roundToDouble();
    return whole != value && math.pow(base, whole) == x ? whole : value;
  }

  static double _ln(double x) => x.isFinite && x > 0 ? math.log(x) : double.nan;

  static double _exp(double x) => x.isFinite ? math.exp(x) : double.nan;

  static double _powNum(double a, double b) =>
      a.isFinite && b.isFinite ? math.pow(a, b).toDouble() : double.nan;

  static Object? _let(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length < 3 || args.length.isEven) {
      return const FormulaErrorValue('#VALUE!');
    }
    final previous = Map<String, Object?>.of(ctx.lets);
    try {
      for (int i = 0; i < args.length - 1; i += 2) {
        final FormulaNode nameNode = args[i];
        final String name =
            (nameNode is NamedRangeNode
                    ? nameNode.name
                    : formulaString(nameNode.eval(ctx)))
                .toUpperCase();
        if (name.isEmpty) {
          return const FormulaErrorValue('#VALUE!');
        }
        ctx.lets[name] = evaluateArrayOperand(args[i + 1], ctx);
      }
      return evaluateArrayOperand(args.last, ctx);
    } finally {
      ctx.lets
        ..clear()
        ..addAll(previous);
    }
  }

  static Object? _textFmt(List<Object?> vals, bool use1904, String locale) {
    if (vals.isEmpty) {
      return '';
    }
    final String fmt = vals.length > 1 ? formulaString(vals[1]) : '0';
    final double? n = asFormulaNumber(vals[0]);
    if (n == null) return applyNumberFormat(formulaString(vals[0]), fmt);
    if (!n.isFinite) return const FormulaErrorValue('#VALUE!');
    final germanSyntax = RegExp(
      r'^de([-_]|$)',
      caseSensitive: false,
    ).hasMatch(locale);
    final format = _dateTextFormat(fmt, germanSyntax);
    if (format != null) {
      if (format.invalid) return const FormulaErrorValue('#VALUE!');
      final date = _date(n, use1904);
      if (date == null) return const FormulaErrorValue('#VALUE!');
      final serial = n.floor();
      final firstDay = !use1904 && serial == 0;
      final leapDay = !use1904 && serial == 60;
      return formatExcelDate(
        firstDay ? date.add(const Duration(days: 1)) : date,
        format.mask,
        germanNames: format.germanNames,
        lowercaseMonthIsMinute: format.germanSyntax,
        serial: n,
        calendarDay: firstDay ? 0 : (leapDay ? 29 : null),
        calendarWeekday: !use1904 && serial < 60
            ? (date.weekday + 5) % 7 + 1
            : null,
      );
    }
    if (fmt == '@' || germanSyntax && fmt.toLowerCase() == 'standard') {
      final plain = formulaString(n);
      return germanSyntax ? plain.replaceFirst('.', ',') : plain;
    }
    if (fmt.toLowerCase() == 'general') {
      return germanSyntax
          ? const FormulaErrorValue('#VALUE!')
          : formulaString(n);
    }
    final formatted = applyNumberFormat(
      n,
      fmt,
      decimalSeparator: germanSyntax ? ',' : '.',
      groupSeparator: germanSyntax ? '.' : ',',
    );
    if (formatted.startsWith('RED:') && fmt.contains('[Red]')) {
      return formatted.substring(4);
    }
    return formatted;
  }

  static final _dateMaskParts = RegExp(r'\\.|"[^"]*"|\[[^\]]*\]|[a-zA-Z]+');
  static final _dateTokens = RegExp(r'^[ymdhs]+$', caseSensitive: false);
  static final _germanDateTokens = RegExp(
    r'^[jtmdyhs]+$',
    caseSensitive: false,
  );

  static ({String mask, bool germanNames, bool germanSyntax, bool invalid})?
  _dateTextFormat(String input, bool germanSyntax) {
    var hasDateTokens = false;
    var germanNames = false;
    var foreignDateToken = false;
    final localSyntax =
        germanSyntax ||
        _dateMaskParts.allMatches(input).any((match) {
          final token = match[0]!;
          return _germanDateTokens.hasMatch(token) &&
              RegExp(r'jj|tt', caseSensitive: false).hasMatch(token);
        });
    final mask = input.replaceAllMapped(_dateMaskParts, (match) {
      final token = match[0]!;
      final lower = token.toLowerCase();
      if (lower == r'[$-407]' || lower == r'[$-de-de]') {
        germanNames = true;
      }
      if (const {'[h]', '[hh]', '[m]', '[mm]', '[s]', '[ss]'}.contains(lower)) {
        hasDateTokens = true;
      }
      final tokenPattern = localSyntax ? _germanDateTokens : _dateTokens;
      if (!tokenPattern.hasMatch(token)) return token;
      hasDateTokens = true;
      if (!localSyntax) return token;
      return token.replaceAllMapped(
        RegExp(r'j+|t+|d+|y+', caseSensitive: false),
        (part) {
          final code = part[0]!;
          final letter = code[0].toLowerCase();
          if (letter == 'd' || letter == 'y') foreignDateToken = true;
          return switch (letter) {
            'j' => code.length >= 4 ? 'yyyy' : 'yy',
            't' => List.filled(code.length, 'd').join(),
            _ => '"$code"',
          };
        },
      );
    });
    if (!hasDateTokens) return null;
    final separators = input.replaceAll(_dateMaskParts, '');
    if (RegExp(r'[0#?]').hasMatch(separators) &&
        !RegExp(r's+[.,]0{1,3}$', caseSensitive: false).hasMatch(input)) {
      return null;
    }
    final invalid =
        foreignDateToken &&
        (separators.contains('/') || RegExp(r'\[\$-[^\]]+\]').hasMatch(input));
    return (
      mask: mask,
      germanNames: germanNames,
      germanSyntax: localSyntax,
      invalid: invalid,
    );
  }

  static Object? _indirect(FormulaContext ctx, List<Object?> vals) {
    try {
      final target = _indirectTarget(ctx, vals);
      return target is FormulaNode ? evaluateArrayOperand(target, ctx) : target;
    } on UnsupportedError catch (error) {
      return FormulaErrorValue('#ERROR! $error', isUnsupported: true);
    } on Object {
      return const FormulaErrorValue('#REF!');
    }
  }

  static Object _indirectTarget(
    FormulaContext ctx,
    List<Object?> vals, {
    bool allowWholeAxis = false,
  }) {
    if (vals.isEmpty) {
      return const FormulaErrorValue('#REF!');
    }
    final errors = flattenValues(vals).whereType<FormulaErrorValue>();
    if (errors.isNotEmpty) return errors.first;
    if (vals.length > 1 && !_truth(vals[1])) {
      return const FormulaErrorValue(
        '#ERROR! R1C1 INDIRECT is not evaluated',
        isUnsupported: true,
      );
    }
    final String ref = FormulaTables.expand(
      formulaString(vals[0]).trim(),
      ctx.workbook,
      ctx.sheet,
      ctx.origin,
    );
    if (ref.contains('[') || ref.contains(']')) {
      return const FormulaErrorValue(
        '#ERROR! External or structured INDIRECT references are not evaluated',
        isUnsupported: true,
      );
    }
    if (ref.startsWith('=')) return const FormulaErrorValue('#REF!');
    try {
      final target = parseFormula(ref);
      if (target is CellNode) {
        if (!_validCell(target.ref)) return const FormulaErrorValue('#REF!');
        return target;
      }
      if (target is RangeNode) {
        if (!_validCell(target.range.start) || !_validCell(target.range.end)) {
          return const FormulaErrorValue('#REF!');
        }
        return target;
      }
      if (allowWholeAxis && target is WholeAxisRangeNode) return target;
      if (target is NamedRangeNode) {
        final definition = target.resolve(ctx.workbook, ctx.sheet);
        if (definition is SmlNamedRange) return target;
        if (definition is SmlFormulaName) {
          return const FormulaErrorValue(
            '#ERROR! Computed INDIRECT names are not evaluated',
            isUnsupported: true,
          );
        }
      }
      return const FormulaErrorValue('#REF!');
    } on UnsupportedError catch (error) {
      return FormulaErrorValue('#ERROR! $error', isUnsupported: true);
    } on Object {
      return const FormulaErrorValue('#REF!');
    }
  }

  static bool _validCell(SmlCellRef ref) =>
      ref.col >= 0 && ref.col < 16384 && ref.row >= 0 && ref.row < 1048576;

  static Object _offsetTarget(FormulaContext ctx, List<FormulaNode> args) {
    if (args.isEmpty) {
      return const FormulaErrorValue('#VALUE!');
    }
    // The first argument supplies an address. Only evaluate the offsets.
    final vals = <Object?>[null, for (final arg in args.skip(1)) arg.eval(ctx)];
    final unsupported = FormulaErrorValue.unsupportedIn(vals);
    if (unsupported != null) return unsupported;
    final errors = flattenValues(vals).whereType<FormulaErrorValue>();
    if (errors.isNotEmpty) return errors.first;
    SmlRange? range;
    SmlWorksheet? target = ctx.sheet;
    final FormulaNode first = args[0];
    if (_isExternal(first, ctx)) {
      throw UnsupportedError('OFFSET of external references');
    }
    if (first is CellNode) {
      range = SmlRange(first.ref, first.ref);
      target = first.sheetName == null
          ? ctx.sheet
          : ctx.workbook.sheetByName(first.sheetName!);
    } else if (first is RangeNode) {
      range = first.range;
      target = first.sheetName == null
          ? ctx.sheet
          : ctx.workbook.sheetByName(first.sheetName!);
    } else if (first is NamedRangeNode) {
      final definition = first.resolve(ctx.workbook, ctx.sheet);
      if (first.sheetName != null || definition?.localSheetId != null) {
        // OFFSET requires dynamic target dependencies beyond a name's range.
        // Do not accidentally extend it by the new scoped-name parser.
        throw UnsupportedError('OFFSET of scoped names is not evaluated');
      }
      final SmlNamedRange? named = ctx.workbook.namedRange(first.name);
      range = named?.range;
      target = named == null ? null : ctx.workbook.sheetByName(named.sheetName);
    }
    if (range == null) {
      return const FormulaErrorValue('#VALUE!');
    }
    if (target == null) return const FormulaErrorValue('#REF!');
    final origin = SmlCellRef(range.minCol, range.minRow);
    final int rows = (_n(vals, 1) ?? 0).toInt();
    final int cols = (_n(vals, 2) ?? 0).toInt();
    final int height = vals.length > 3
        ? (_n(vals, 3) ?? 1).toInt()
        : range.maxRow - range.minRow + 1;
    final int width = vals.length > 4
        ? (_n(vals, 4) ?? 1).toInt()
        : range.maxCol - range.minCol + 1;
    final SmlCellRef start = SmlCellRef(origin.col + cols, origin.row + rows);
    final end = SmlCellRef(start.col + width - 1, start.row + height - 1);
    if (height <= 0 || width <= 0 || !_validCell(start) || !_validCell(end)) {
      return const FormulaErrorValue('#REF!');
    }
    if (height == 1 && width == 1) {
      return CellNode(start, sheetName: target.name);
    }
    return RangeNode(SmlRange(start, end), sheetName: target.name);
  }

  static Object? _edate(List<Object?> vals, bool use1904) {
    final DateTime? d = _date(vals.isEmpty ? null : vals[0], use1904);
    if (d == null) {
      return const FormulaErrorValue('#VALUE!');
    }
    final int months = (_n(vals, 1) ?? 0).toInt();
    final int endDay = DateTime.utc(d.year, d.month + months + 1, 0).day;
    final DateTime next = DateTime.utc(
      d.year,
      d.month + months,
      math.min(d.day, endDay),
    );
    return _dateSerial(next, use1904);
  }

  static Object? _eomonth(List<Object?> vals, bool use1904) {
    final DateTime? d = _date(vals.isEmpty ? null : vals[0], use1904);
    if (d == null) {
      return const FormulaErrorValue('#VALUE!');
    }
    final int months = (_n(vals, 1) ?? 0).toInt();
    final DateTime next = DateTime.utc(d.year, d.month + months + 1, 0);
    return _dateSerial(next, use1904);
  }

  static Object? _networkdays(List<Object?> vals, bool use1904) {
    final DateTime? start = _date(vals.isEmpty ? null : vals[0], use1904);
    final DateTime? end = _date(vals.length < 2 ? null : vals[1], use1904);
    if (start == null || end == null) {
      return const FormulaErrorValue('#VALUE!');
    }
    DateTime a = start;
    DateTime b = end;
    var sign = 1;
    if (a.isAfter(b)) {
      final DateTime tmp = a;
      a = b;
      b = tmp;
      sign = -1;
    }
    var count = 0;
    var cursor = DateTime.utc(a.year, a.month, a.day);
    final DateTime last = DateTime.utc(b.year, b.month, b.day);
    while (!cursor.isAfter(last)) {
      if (cursor.weekday <= DateTime.friday) {
        count++;
      }
      cursor = cursor.add(const Duration(days: 1));
    }
    return count * sign;
  }

  static Object? _formulatext(List<FormulaNode> args, FormulaContext ctx) {
    if (args.isEmpty) {
      return const FormulaErrorValue('#N/A');
    }
    final FormulaNode first = args.first;
    if (_isExternal(first, ctx)) {
      throw UnsupportedError('FORMULATEXT of external references');
    }
    if (first is CellNode) {
      final SmlWorksheet? sheet = first.sheetName == null
          ? ctx.sheet
          : ctx.workbook.sheetByName(first.sheetName!);
      final String? formula = sheet?.cellOrNull(first.ref)?.formula;
      if (formula == null || formula.isEmpty) {
        return const FormulaErrorValue('#N/A');
      }
      return formula.startsWith('=') ? formula : '=$formula';
    }
    return const FormulaErrorValue('#N/A');
  }

  static Object? _transpose(List<FormulaNode> args, FormulaContext ctx) {
    if (args.isEmpty) {
      return const FormulaErrorValue('#VALUE!');
    }
    final FormulaNode first = args.first;
    if (first is! RangeNode) {
      return first.eval(ctx);
    }
    final SmlRange range = first.range;
    final int rows = range.maxRow - range.minRow + 1;
    final int cols = range.maxCol - range.minCol + 1;
    final SmlWorksheet? sheet = first.sheetName == null
        ? ctx.sheet
        : ctx.workbook.sheetByName(first.sheetName!);
    final List<List<Object?>> grid = <List<Object?>>[
      for (int c = 0; c < cols; c++)
        <Object?>[
          for (int r = 0; r < rows; r++)
            ctx.valueOf(
              SmlCellRef(range.minCol + c, range.minRow + r),
              onSheet: sheet,
            ),
        ],
    ];
    if (grid.length == 1 && grid.first.length == 1) {
      return grid.first.first;
    }
    return FormulaSpill(grid);
  }

  /// The rate at which the first argument is worth nothing today.
  static Object? _irr(
    List<FormulaNode> args,
    List<Object?> vals,
    FormulaContext ctx,
  ) {
    const failed = FormulaErrorValue('#NUM!');
    final flows = _numbers(args.take(1).toList(), vals.take(1).toList(), ctx);
    if (flows is! List<double>) return flows;
    if (!flows.any((flow) => flow > 0) || !flows.any((flow) => flow < 0)) {
      return failed;
    }
    double worth(double rate) {
      var sum = 0.0;
      for (final flow in flows.reversed) {
        sum = sum / (1 + rate) + flow;
      }
      return sum;
    }

    final guess = _n(vals, 1) ?? 0.1;
    if (guess <= -1) return ctx.error('#VALUE!');
    var rate = guess;
    for (var i = 0; i < 40; i++) {
      final value = worth(rate);
      const step = 1e-7;
      final slope = (worth(rate + step) - worth(rate - step)) / (2 * step);
      final next = rate - value / slope;
      if (!next.isFinite || next <= -1) break;
      if ((next - rate).abs() < 1e-13 * math.max(1, next.abs())) return next;
      if ((next - rate).abs() < 1e-10 && i > 20) return next;
      rate = next;
    }
    // Look for a place where the worth changes its sign, from the guess on.
    const marks = [
      -0.99, -0.9, -0.7, -0.5, -0.3, -0.1, 0.0, 0.1, 0.3, 0.6, 1.0, 2.0, 5.0, //
      10.0, 100.0, 1000.0,
    ];
    (double, double)? best;
    for (var i = 1; i < marks.length; i++) {
      final (low, high) = (marks[i - 1], marks[i]);
      if ((worth(low) < 0) == (worth(high) < 0)) continue;
      double distance((double, double) span) =>
          math.max(0, math.max(span.$1 - guess, guess - span.$2));
      if (best == null || distance((low, high)) < distance(best)) {
        best = (low, high);
      }
    }
    if (best == null) return failed;
    var (low, high) = best;
    final negative = worth(low) < 0;
    for (var i = 0; i < 200 && high - low > 1e-15 * high.abs(); i++) {
      final middle = (low + high) / 2;
      if ((worth(middle) < 0) == negative) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return (low + high) / 2;
  }

  static Object? _time(List<Object?> vals) {
    final double h = _n(vals, 0) ?? 0;
    final double m = _n(vals, 1) ?? 0;
    final double s = _n(vals, 2) ?? 0;
    return ((h + m / 60 + s / 3600) / 24) % 1;
  }

  static Object? _days(List<Object?> vals, bool use1904) {
    final DateTime? end = _date(vals.isEmpty ? null : vals[0], use1904);
    final DateTime? start = _date(vals.length < 2 ? null : vals[1], use1904);
    if (end == null || start == null) {
      return const FormulaErrorValue('#VALUE!');
    }
    return end.difference(start).inDays.toDouble();
  }

  static Object _datedif(List<Object?> vals, FormulaContext ctx) {
    final invalid = ctx.error('#VALUE!');
    const units = {'Y', 'M', 'D', 'MD', 'YM', 'YD'};
    if (vals.length != 3 || vals[2] is! String) return invalid;
    final unit = (vals[2] as String).toUpperCase();
    if (!units.contains(unit)) return invalid;
    final use1904 = ctx.workbook.uses1904Dates;
    final locale = ctx.workbook.formulaLocale ?? Intl.getCurrentLocale();
    final startSerial = _datedifSerial(vals[0], use1904, locale);
    final endSerial = _datedifSerial(vals[1], use1904, locale);
    if (startSerial == null || endSerial == null) return invalid;
    final lastSerial = use1904 ? 2957003 : 2958465;
    if (!startSerial.isFinite ||
        !endSerial.isFinite ||
        startSerial < 0 ||
        endSerial > lastSerial ||
        startSerial > endSerial) {
      return ctx.error('#NUM!');
    }
    final startDayNumber = startSerial.floor();
    final endDayNumber = endSerial.floor();
    if (unit == 'D') return endDayNumber - startDayNumber;

    final start = _date(startDayNumber, use1904)!;
    final end = _date(endDayNumber, use1904)!;
    int month(DateTime date, int serial) =>
        !use1904 && serial == 0 ? 1 : date.month;
    int day(DateTime date, int serial) => switch (serial) {
      0 when !use1904 => 0,
      60 when !use1904 => 29,
      _ => date.day,
    };
    final startMonth = month(start, startDayNumber);
    final endMonth = month(end, endDayNumber);
    final startDay = day(start, startDayNumber);
    final endDay = day(end, endDayNumber);
    final startYear = !use1904 && startDayNumber == 0 ? 1900 : start.year;
    final endYear = !use1904 && endDayNumber == 0 ? 1900 : end.year;
    final months =
        (endYear - startYear) * 12 +
        endMonth -
        startMonth -
        (endDay < startDay ? 1 : 0);
    return switch (unit) {
      'Y' => months ~/ 12,
      'M' => months,
      'YM' => months % 12,
      'MD' =>
        endDay >= startDay
            ? endDay - startDay
            : DateTime.utc(endYear, endMonth, 0).day + endDay - startDay,
      // Excel measures YD on the starting year's calendar. Crossing February
      // can therefore have a different result from measuring on the end year.
      _ =>
        _datedifCalendarSerial(
              startYear +
                  (endMonth < startMonth ||
                          (endMonth == startMonth && endDay < startDay)
                      ? 1
                      : 0),
              endMonth,
              endDay,
              use1904,
            ) -
            startDayNumber,
    };
  }

  static int _datedifCalendarSerial(
    int year,
    int month,
    int day,
    bool use1904,
  ) {
    if (!use1904 && year == 1900 && month == 2 && day == 29) return 60;
    return _dateSerial(DateTime.utc(year, month, day), use1904).toInt();
  }

  static double? _datedifSerial(Object? value, bool use1904, String locale) {
    if (value is List || value is FormulaSpill) return null;
    if (value == null) return 0;
    if (value is DateTime) {
      return _dateSerial(
        DateTime.utc(value.year, value.month, value.day),
        use1904,
      );
    }
    final number = asFormulaNumber(value);
    if (number != null || value is! String) return number;
    final parsed = parseFormulaDateInput(value, locale);
    if (parsed?.fictitiousLeapDay == true && !use1904) return 60;
    final date = parsed?.date;
    if (date == null || parsed!.fictitiousLeapDay) return null;
    return _dateSerial(date, use1904);
  }

  static Object? _sequence(List<Object?> vals) {
    final int rows = (_n(vals, 0) ?? 1).toInt().clamp(1, 100);
    final int cols = (vals.length > 1 ? (_n(vals, 1) ?? 1) : 1).toInt().clamp(
      1,
      50,
    );
    final double start = _n(vals, 2) ?? 1;
    final double step = _n(vals, 3) ?? 1;
    var value = start;
    final List<List<Object?>> grid = <List<Object?>>[];
    for (int r = 0; r < rows; r++) {
      final List<Object?> row = <Object?>[];
      for (int c = 0; c < cols; c++) {
        row.add(value);
        value += step;
      }
      grid.add(row);
    }
    if (rows == 1 && cols == 1) {
      return grid.first.first;
    }
    return FormulaSpill(grid);
  }
}
