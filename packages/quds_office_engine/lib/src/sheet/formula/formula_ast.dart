import 'dart:math' as math;

import '../model/sml_analysis.dart';
import '../model/sml_workbook.dart';
import 'formula_eval.dart';
import 'formula_functions.dart';

/// Enum FormulaTokenKind.
enum FormulaTokenKind {
  number,
  string,
  error,
  boolTrue,
  boolFalse,
  name,
  cell,
  range,
  wholeAxisRange,
  op,
  comma,
  lparen,
  rparen,
  eof,
}

/// Class FormulaToken.
class FormulaToken {
  /// FormulaToken API.
  const FormulaToken(
    this.kind,
    this.lexeme, {
    this.number,
    this.start = 0,
    this.end = 0,
  });

  /// kind API.
  final FormulaTokenKind kind;

  /// lexeme API.
  final String lexeme;

  /// number API.
  final double? number;

  /// Offsets into the original formula string, including a leading `=`.
  final int start;

  /// end API.
  final int end;
}

/// Class FormulaNode.
sealed class FormulaNode {
  /// eval API.
  Object? eval(FormulaContext ctx);
}

/// Internal error provenance during scalar-cache evaluation. Public evaluator
/// entry points unwrap these markers back to the existing String error codes.
class FormulaErrorValue {
  const FormulaErrorValue(this.code, {this.isUnsupported = false});
  final String code;

  /// Evaluation capability, distinct from the spelling of a real native error.
  final bool isUnsupported;

  /// Finds missing evaluator capability even when a range or spill carries it.
  /// Ordinary native errors remain distinct and may be consumed by IFERROR,
  /// COUNT and the other functions that intentionally handle them.
  static FormulaErrorValue? unsupportedIn(Object? value) {
    if (value is FormulaErrorValue) {
      return value.isUnsupported ? value : null;
    }
    final Iterable<Object?>? values = switch (value) {
      FormulaSpill(:final rows) => rows,
      List<Object?>() => value,
      _ => null,
    };
    if (values != null) {
      for (final item in values) {
        final error = unsupportedIn(item);
        if (error != null) return error;
      }
    }
    return null;
  }

  @override
  String toString() => code;

  static Object? unwrap(Object? value) => switch (value) {
    FormulaErrorValue(:final code) => code,
    FormulaSpill(:final rows) => FormulaSpill([
      for (final row in rows) [for (final item in row) unwrap(item)],
    ]),
    List<Object?>() => [for (final item in value) unwrap(item)],
    _ => value,
  };
}

/// Hard bounds for one formula recalculation run.
///
/// Excel-compatible evaluation is not a security boundary: a small workbook
/// can contain a whole-column range, a repeated string or a deeply recursive
/// dependency chain. These counters make the open/edit path fail with a typed
/// limit instead of freezing the isolate or exhausting memory.
class FormulaBudget {
  FormulaBudget({
    this.maxRangeCells = 2000000,
    this.maxEvaluations = 1000000,
    this.maxTextChars = 1000000,
  });

  final int maxRangeCells;
  final int maxEvaluations;
  final int maxTextChars;
  int rangeCells = 0;
  int evaluations = 0;
  int textChars = 0;

  void spendRange(int cells) {
    if (cells < 0 || rangeCells > maxRangeCells - cells) {
      throw const FormulaBudgetException('Formula range exceeds its limit');
    }
    rangeCells += cells;
  }

  void spendEvaluation() {
    if (++evaluations > maxEvaluations) {
      throw const FormulaBudgetException(
        'Formula evaluation exceeds its limit',
      );
    }
  }

  void spendText(int chars) {
    if (chars < 0 || textChars > maxTextChars - chars) {
      throw const FormulaBudgetException('Formula text exceeds its limit');
    }
    textChars += chars;
  }
}

/// A bounded formula pass was stopped before it could exhaust the process.
class FormulaBudgetException implements Exception {
  const FormulaBudgetException(this.message);

  final String message;

  @override
  String toString() => 'FormulaBudgetException: $message';
}

/// Class FormulaContext.
class FormulaContext {
  /// FormulaContext API.
  FormulaContext({
    required this.workbook,
    required this.sheet,
    required this.origin,
    this.onCircular,
    this.resolveCell,
    FormulaBudget? budget,
  }) : budget = budget ?? FormulaBudget(),
       _stack = <String>{};

  FormulaContext._cell(FormulaContext parent, this.sheet, this.origin)
    : workbook = parent.workbook,
      onCircular = parent.onCircular,
      resolveCell = parent.resolveCell,
      budget = parent.budget,
      _stack = parent._stack,
      _typedErrors = parent._typedErrors;

  /// workbook API.
  final SmlWorkbook workbook;

  /// sheet API.
  final SmlWorksheet sheet;

  /// origin API.
  final SmlCellRef origin;

  /// Function API.
  final void Function(SmlCellRef ref)? onCircular;

  /// Optional recalculation-run resolver. It returns fresh, typed results while
  /// leaving workbook caches unchanged until the entire run has evaluated.
  final Object? Function(SmlWorksheet sheet, SmlCellRef ref)? resolveCell;

  /// Shared counters for the complete recalculation run, if bounded.
  final FormulaBudget? budget;
  final Set<String> _stack;
  var _typedErrors = false;

  /// Whether actual error producers must retain their distinct scalar type.
  bool get tracksErrorTypes => _typedErrors;

  /// Scoped evaluation metadata; it never changes workbook cells.
  T withErrorTypes<T>(T Function() evaluate) {
    final before = _typedErrors;
    _typedErrors = true;
    try {
      return evaluate();
    } finally {
      _typedErrors = before;
    }
  }

  /// Emits an actual evaluation error without confusing literal text with it.
  Object error(String code, {bool unsupported = false}) =>
      _typedErrors ? FormulaErrorValue(code, isUnsupported: unsupported) : code;

  /// Nonfinite scalar results are calculation errors, not truthy values that
  /// comparisons, IF or a downstream function may silently consume.
  Object? finiteScalar(Object? value) =>
      value is num && !value.isFinite ? error('#NUM!') : value;

  /// LET bindings (uppercase name → value).
  final Map<String, Object?> lets = <String, Object?>{};

  /// valueOf API.
  Object? valueOf(SmlCellRef ref, {SmlWorksheet? onSheet}) {
    budget?.spendEvaluation();
    final SmlWorksheet target = onSheet ?? sheet;
    final resolver = resolveCell;
    if (resolver != null) {
      final value = finiteScalar(resolver(target, ref));
      return tracksErrorTypes ? value : FormulaErrorValue.unwrap(value);
    }
    final String key = '${target.name}!${ref.a1}';
    if (!_stack.add(key)) {
      onCircular?.call(ref);
      return error('#CIRC!');
    }
    try {
      final cell = target.cellOrNull(ref);
      if (cell == null) return null;
      if (cell.formula != null &&
          cell.formula!.isNotEmpty &&
          (cell.value == null || cell.value == cell.formula)) {
        // A referenced formula owns its worksheet scope and LET bindings.
        // Share only recursion/error state with the caller.
        final child = FormulaContext._cell(this, target, ref);
        return tracksErrorTypes
            ? evaluateFormulaForCache(cell.formula!, child)
            : evaluateFormula(cell.formula!, child);
      }
      final value = finiteScalar(cell.value);
      return tracksErrorTypes &&
              cell.type == SmlCellType.error &&
              value is String
          ? FormulaErrorValue(value)
          : value;
    } finally {
      _stack.remove(key);
    }
  }
}

/// Class LiteralNode.
class LiteralNode extends FormulaNode {
  /// LiteralNode API.
  LiteralNode(this.value);

  /// value API.
  final Object? value;

  @override
  /// eval API.
  Object? eval(FormulaContext ctx) {
    if (value is String) {
      final String key = (value as String).toUpperCase();
      if (ctx.lets.containsKey(key)) {
        return ctx.finiteScalar(ctx.lets[key]);
      }
    }
    return ctx.finiteScalar(value);
  }
}

/// A spilled array written into adjacent cells (SEQUENCE).
class FormulaSpill {
  /// FormulaSpill API.
  FormulaSpill(this.rows);

  /// rows API.
  final List<List<Object?>> rows;
}

/// Resolves a workbook defined name.
class NamedRangeNode extends FormulaNode {
  /// NamedRangeNode API.
  NamedRangeNode(this.name, {this.sheetName});

  /// name API.
  final String name;

  /// Explicit worksheet owner, distinct from the definition's target sheet.
  final String? sheetName;

  /// Shared with dependency collection so scope lookup cannot disagree.
  SmlDefinedName? resolve(SmlWorkbook book, SmlWorksheet current) {
    final owner = sheetName == null ? current : book.sheetByName(sheetName!);
    if (owner == null) return null;
    return book.definedName(name, onSheet: owner, localOnly: sheetName != null);
  }

  @override
  Object? eval(FormulaContext ctx) {
    final String key = name.toUpperCase();
    if (sheetName == null && ctx.lets.containsKey(key)) {
      return ctx.lets[key];
    }
    final SmlRange? table = sheetName == null
        ? SmlTable.resolveRef(ctx.sheet, name)
        : null;
    if (table != null) {
      if (table.isSingleCell) {
        return ctx.valueOf(table.start);
      }
      return RangeNode(table).eval(ctx);
    }
    if (sheetName != null && ctx.workbook.sheetByName(sheetName!) == null) {
      return ctx.error('#REF!');
    }
    final found = resolve(ctx.workbook, ctx.sheet);
    if (found == null) {
      if (sheetName != null) {
        // The bounded evaluator implements worksheet-local qualification.
        // A possible workbook/external-name interpretation must retain cache.
        throw UnsupportedError(
          'No worksheet-local definition for $sheetName!$name',
        );
      }
      return ctx.error('#NAME?', unsupported: true);
    }
    if (found is SmlFormulaName) return _scalar(found.formula, ctx);
    found as SmlNamedRange;
    final SmlWorksheet? sheet = ctx.workbook.sheetByName(found.sheetName);
    if (sheet == null) {
      return ctx.error('#REF!');
    }
    if (found.range.isSingleCell) {
      return ctx.valueOf(found.range.start, onSheet: sheet);
    }
    return RangeNode(found.range, sheetName: found.sheetName).eval(ctx);
  }

  static Object _scalar(String formula, FormulaContext ctx) {
    final raw = formula.trim();
    if (raw.toUpperCase() == 'TRUE') return true;
    if (raw.toUpperCase() == 'FALSE') return false;
    if (RegExp(
      r'^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$',
    ).hasMatch(raw)) {
      final number = double.tryParse(raw);
      if (number != null && number.isFinite) return number;
    }
    if (RegExp(r'^"(?:[^"]|"")*"$').hasMatch(raw)) {
      return raw.substring(1, raw.length - 1).replaceAll('""', '"');
    }
    if (const {
      '#NULL!',
      '#DIV/0!',
      '#VALUE!',
      '#REF!',
      '#NAME?',
      '#NUM!',
      '#N/A',
    }.contains(raw)) {
      return ctx.error(raw);
    }
    // Throw through aggregators: returning a generic name-error string here
    // could be ignored as text and replace a native cache with a false zero.
    throw UnsupportedError('Unmodeled defined-name expression $formula');
  }
}

/// Class CellNode.
class CellNode extends FormulaNode {
  /// CellNode API.
  CellNode(this.ref, {this.sheetName});

  /// ref API.
  final SmlCellRef ref;

  /// sheetName API.
  final String? sheetName;

  @override
  /// eval API.
  Object? eval(FormulaContext ctx) {
    final SmlWorksheet? sheet = sheetName == null
        ? ctx.sheet
        : ctx.workbook.sheetByName(sheetName!);
    if (sheet == null) return ctx.error('#REF!');
    return ctx.valueOf(ref, onSheet: sheet);
  }
}

/// A single cell resolved from a saved external workbook cache.
class ExternalCellNode extends FormulaNode {
  ExternalCellNode(this.linkIndex, this.sheetName, this.ref);

  final int linkIndex;
  final String sheetName;
  final SmlCellRef ref;

  @override
  Object eval(FormulaContext ctx) {
    final value = ctx
        .workbook
        .externalCellValues[(linkIndex, sheetName.toLowerCase(), ref.a1)];
    if (value == null) {
      throw UnsupportedError('External cell has no stored value');
    }
    return value;
  }
}

/// Class RangeNode.
class RangeNode extends FormulaNode {
  /// RangeNode API.
  RangeNode(this.range, {this.sheetName});

  /// range API.
  final SmlRange range;

  /// sheetName API.
  final String? sheetName;

  @override
  /// eval API.
  Object? eval(FormulaContext ctx) {
    final SmlWorksheet? sheet = sheetName == null
        ? ctx.sheet
        : ctx.workbook.sheetByName(sheetName!);
    if (sheet == null) return ctx.error('#REF!');
    final int width = range.maxCol - range.minCol + 1;
    final int height = range.maxRow - range.minRow + 1;
    ctx.budget?.spendRange(width * height);
    final List<Object?> values = <Object?>[];
    for (final SmlCellRef ref in range.cells) {
      values.add(ctx.valueOf(ref, onSheet: sheet));
    }
    return values;
  }
}

/// An entire row or column span. Only callers that can preserve the semantics
/// of omitted blank cells may consume this reference sparsely.
class WholeAxisRangeNode extends FormulaNode {
  WholeAxisRangeNode(this.range, {this.sheetName});

  final SmlRange range;
  final String? sheetName;

  SmlWorksheet? target(SmlWorkbook book, SmlWorksheet current) =>
      sheetName == null ? current : book.sheetByName(sheetName!);

  Iterable<SmlCellRef> storedCells(
    SmlWorksheet sheet,
    void Function() visit,
  ) sync* {
    for (final row in sheet.rows.values) {
      visit();
      if (row.index < range.minRow || row.index > range.maxRow) continue;
      for (final cell in row.cells.values) {
        visit();
        if (cell.ref.col >= range.minCol &&
            cell.ref.col <= range.maxCol &&
            (cell.value != null || cell.formula?.isNotEmpty == true)) {
          yield cell.ref;
        }
      }
    }
  }

  Object valuesForSum(FormulaContext ctx) {
    final sheet = target(ctx.workbook, ctx.sheet);
    if (sheet == null) return ctx.error('#REF!');
    final refs = storedCells(sheet, () => ctx.budget?.spendRange(1)).toList()
      ..sort((a, b) {
        final rowOrder = a.row.compareTo(b.row);
        return rowOrder == 0 ? a.col.compareTo(b.col) : rowOrder;
      });
    return [
      for (final ref in refs)
        if (ctx.valueOf(ref, onSheet: sheet) case final value?
            when value is num || value is FormulaErrorValue)
          value,
    ];
  }

  @override
  Object? eval(FormulaContext ctx) => ctx.error(
    '#ERROR! Unsupported whole-row or whole-column operation',
    unsupported: true,
  );
}

/// Class BinaryNode.
class BinaryNode extends FormulaNode {
  /// BinaryNode API.
  BinaryNode(this.op, this.left, this.right);

  /// op API.
  final String op;

  /// left API.
  final FormulaNode left;

  /// right API.
  final FormulaNode right;

  @override
  /// eval API.
  Object? eval(FormulaContext ctx) {
    final Object? a = left.eval(ctx);
    final Object? b = right.eval(ctx);
    final unsupported =
        FormulaErrorValue.unsupportedIn(a) ??
        FormulaErrorValue.unsupportedIn(b);
    if (unsupported != null) return unsupported;
    if (a is FormulaErrorValue) return a;
    if (b is FormulaErrorValue) return b;
    if (op == '&') {
      return '${_str(a)}${_str(b)}';
    }
    final arithmetic = const {'+', '-', '*', '/', '^'}.contains(op);
    final double? na = a == null && (arithmetic || b is! String) ? 0 : _num(a);
    final double? nb = b == null && (arithmetic || a is! String) ? 0 : _num(b);
    if (na == null || nb == null) {
      if (op == '=' || op == '<>') {
        final bool eq = _str(a) == _str(b);
        return op == '=' ? eq : !eq;
      }
      return ctx.error('#VALUE!');
    }
    if (!na.isFinite || !nb.isFinite) return ctx.error('#NUM!');
    return ctx.finiteScalar(switch (op) {
      '+' => na + nb,
      '-' => na - nb,
      '*' => na * nb,
      '/' => nb == 0 ? ctx.error('#DIV/0!') : na / nb,
      '^' => math.pow(na, nb).toDouble(),
      '=' => na == nb,
      '<>' => na != nb,
      '<' => na < nb,
      '<=' => na <= nb,
      '>' => na > nb,
      '>=' => na >= nb,
      _ => ctx.error('#VALUE!'),
    });
  }
}

/// Class UnaryNode.
class UnaryNode extends FormulaNode {
  /// UnaryNode API.
  UnaryNode(this.op, this.expr);

  /// op API.
  final String op;

  /// expr API.
  final FormulaNode expr;

  @override
  /// eval API.
  Object? eval(FormulaContext ctx) {
    final value = expr.eval(ctx);
    final unsupported = FormulaErrorValue.unsupportedIn(value);
    if (unsupported != null) return unsupported;
    if (value is FormulaErrorValue) return value;
    final double? n = _num(value);
    if (n == null) {
      return ctx.error('#VALUE!');
    }
    return ctx.finiteScalar(op == '-' ? -n : n);
  }
}

/// Class CallNode.
class CallNode extends FormulaNode {
  /// CallNode API.
  CallNode(this.name, this.args);

  /// name API.
  final String name;

  /// args API.
  final List<FormulaNode> args;

  @override
  /// eval API.
  Object? eval(FormulaContext ctx) => FormulaFunctions.call(name, args, ctx);
}

/// asFormulaNumber helper.
double? asFormulaNumber(Object? v) => _num(v);

/// flattenNumbers helper.
List<double> flattenNumbers(Object? v) {
  /// out API.
  final List<double> out = <double>[];

  /// walk API.
  void walk(Object? x) {
    if (x is List) {
      for (final Object? i in x) {
        walk(i);
      }
      return;
    }
    final double? n = _num(x);
    if (n != null) {
      out.add(n);
    }
  }

  /// walk API.
  walk(v);
  return out;
}

/// flattenValues helper.
List<Object?> flattenValues(Object? v) {
  /// out API.
  final List<Object?> out = <Object?>[];

  /// walk API.
  void walk(Object? x) {
    if (x is List) {
      for (final Object? item in x) {
        walk(item);
      }
      return;
    }
    out.add(x);
  }

  /// walk API.
  walk(v);
  return out;
}

double? _num(Object? v) {
  if (v is num) {
    return v.toDouble();
  }
  if (v is bool) {
    return v ? 1 : 0;
  }
  if (v is String) {
    return double.tryParse(v);
  }
  if (v is List) {
    for (final Object? item in v) {
      final double? n = _num(item);
      if (n != null) {
        return n;
      }
    }
  }
  return null;
}

String _str(Object? value) {
  if (value == null) return '';
  if (value is bool) return value ? 'TRUE' : 'FALSE';
  if (value is double && value == 0) return '0';
  final text = value.toString();
  if (value is double && text.endsWith('.0')) {
    return text.substring(0, text.length - 2);
  }
  return text;
}

/// formulaString helper.
String formulaString(Object? v) => _str(v);
