import 'dart:math' as math;
import 'dart:typed_data';

import 'package:intl/intl.dart';

import '../../office/office_collation.dart';
import '../model/sml_analysis.dart';
import '../model/sml_workbook.dart';
import 'formula_eval.dart';
import 'formula_functions.dart';
import 'typed_cell_input.dart';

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
    this.resolveSpill,
    FormulaBudget? budget,
  }) : budget = budget ?? FormulaBudget(),
       _stack = <String>{};

  FormulaContext._cell(FormulaContext parent, this.sheet, this.origin)
    : workbook = parent.workbook,
      onCircular = parent.onCircular,
      resolveCell = parent.resolveCell,
      resolveSpill = parent.resolveSpill,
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
  final Object? Function(SmlWorksheet sheet, SmlCellRef ref)? resolveSpill;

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

  /// The formula is of the kind that takes the cell beside it from a range
  /// where it needs one value, as all did before Excel had dynamic arrays.
  bool legacyScalar = false;

  /// The number, date or time that [text] stands for, as when it is typed into
  /// a cell.
  double? textNumber(String text) {
    final number = _num(text);
    if (number != null) return number;
    final typed = readTypedCell(
      text,
      locale: workbook.formulaLocale ?? Intl.getCurrentLocale(),
      uses1904Dates: workbook.uses1904Dates,
    ).value;
    return typed is num ? typed.toDouble() : null;
  }

  /// The formula calculated with each value of a range or an array. Its result
  /// can still be a single value.
  bool evaluatedArray = false;

  int _arrayArguments = 0;

  /// Whether a range stands for its cell in the row or column of the formula.
  bool get intersects => legacyScalar && _arrayArguments == 0;

  /// Notes that the formula needs dynamic arrays.
  void usedArray({bool always = false}) {
    if (!legacyScalar && (always || _arrayArguments == 0)) {
      evaluatedArray = true;
    }
  }

  /// Evaluates arguments that are arrays in every kind of formula.
  T inArrays<T>(T Function() evaluate) {
    _arrayArguments++;
    try {
      return evaluate();
    } finally {
      _arrayArguments--;
    }
  }

  /// The value of the cell of [range] in the row or column of the formula.
  Object? _intersection(SmlRange range, SmlWorksheet? target) {
    if (target == null) return error('#REF!');
    final ref = _intersectionRef(range);
    return ref == null ? error('#VALUE!') : valueOf(ref, onSheet: target);
  }

  SmlCellRef? _intersectionRef(SmlRange range) {
    if (range.isSingleCell) {
      return range.start;
    } else if (range.minCol == range.maxCol &&
        origin.row >= range.minRow &&
        origin.row <= range.maxRow) {
      return SmlCellRef(range.minCol, origin.row);
    } else if (range.minRow == range.maxRow &&
        origin.col >= range.minCol &&
        origin.col <= range.maxCol) {
      return SmlCellRef(origin.col, range.minRow);
    }
    return null;
  }

  /// Depth shared by calls within a formula evaluation.
  int lambdaDepth = 0;

  /// LET and LAMBDA bindings (uppercase name → value).
  final Map<String, Object?> lets = <String, Object?>{};

  /// Visits stored values and formulas without creating missing cells.
  Iterable<SmlCellRef> storedCellsIn(SmlWorksheet sheet, SmlRange range) =>
      scanStoredCells(sheet, range, () => budget?.spendRange(1));

  /// Reads stored references in the same row-major order as a dense range.
  List<SmlCellRef> storedCellsInRowOrder(SmlWorksheet sheet, SmlRange range) =>
      storedCellsIn(sheet, range).toList()..sort((a, b) {
        final rowOrder = a.row.compareTo(b.row);
        return rowOrder == 0 ? a.col.compareTo(b.col) : rowOrder;
      });

  /// Shares sparse traversal with callers that maintain their own work budget.
  static Iterable<SmlCellRef> scanStoredCells(
    SmlWorksheet sheet,
    SmlRange range,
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
        final result = tracksErrorTypes
            ? evaluateFormulaForCache(cell.formula!, child)
            : evaluateFormula(cell.formula!, child);
        return result is FormulaSpill ? result.rows.first.first : result;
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

/// Evaluates an array operand while preserving its row and column boundaries.
Object? evaluateArrayOperand(FormulaNode node, FormulaContext ctx) =>
    switch (node) {
      RangeNode() => node.evalArray(ctx),
      NamedRangeNode() => node.evalArray(ctx),
      BinaryNode() => node.evalArray(ctx),
      UnaryNode() => node.evalArray(ctx),
      _ => node.eval(ctx),
    };

/// Evaluates an argument of which one value is needed. An array gives a result
/// for each of its values.
Object? evaluateOperand(FormulaNode node, FormulaContext ctx) {
  if (!ctx.intersects) return evaluateArrayOperand(node, ctx);
  SmlWorksheet? sheet(String? name) =>
      name == null ? ctx.sheet : ctx.workbook.sheetByName(name);
  return switch (node) {
    RangeNode(:final range, :final sheetName) ||
    WholeAxisRangeNode(
      :final range,
      :final sheetName,
    ) => ctx._intersection(range, sheet(sheetName)),
    ExternalRangeNode() => switch (ctx._intersectionRef(node.range)) {
      final ref? => node.cachedValue(ctx.workbook, ref),
      null => ctx.error('#VALUE!'),
    },
    NamedRangeNode() => switch (node.target(ctx)) {
      (:final range, :final sheet) => ctx._intersection(range, sheet),
      null => switch (node.externalTarget(ctx)) {
        final external? => evaluateOperand(external, ctx),
        null => node.eval(ctx),
      },
    },
    _ => node.eval(ctx),
  };
}

/// A value that is known already.
class ValueNode extends FormulaNode {
  /// ValueNode API.
  ValueNode(this.value);

  /// value API.
  final Object? value;

  @override
  Object? eval(FormulaContext ctx) => value;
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
    if (value case FormulaSpill(:final rows)) {
      return FormulaSpill([
        for (final row in rows)
          [for (final item in row) ctx.finiteScalar(item)],
      ]);
    }
    return ctx.finiteScalar(value);
  }
}

/// A rectangular array that can be used as an operand or spilled into cells.
class FormulaSpill {
  /// FormulaSpill API.
  FormulaSpill(this.rows);

  /// rows API.
  final List<List<Object?>> rows;
}

/// Resolves a workbook defined name.
class NamedRangeNode extends FormulaNode {
  /// NamedRangeNode API.
  NamedRangeNode(String name, {this.sheetName})
    : name = sheetName == null
          ? FormulaFunctions.lambdaParameterName(name)
          : name;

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

  /// A local binding or table shadows a workbook name.
  ExternalRangeNode? externalTarget(FormulaContext ctx) {
    if (sheetName == null &&
        (ctx.lets.containsKey(name.toUpperCase()) ||
            SmlTable.resolveRef(ctx.sheet, name) != null)) {
      return null;
    }
    return ExternalRangeNode.fromDefinition(resolve(ctx.workbook, ctx.sheet));
  }

  /// The range that this name stands for, if any.
  ({SmlRange range, SmlWorksheet? sheet})? target(FormulaContext ctx) {
    if (sheetName == null) {
      if (ctx.lets.containsKey(name.toUpperCase())) return null;
      final table = SmlTable.resolveRef(ctx.sheet, name);
      if (table != null) return (range: table, sheet: ctx.sheet);
    }
    final found = resolve(ctx.workbook, ctx.sheet);
    return found is SmlNamedRange
        ? (range: found.range, sheet: ctx.workbook.sheetByName(found.sheetName))
        : null;
  }

  @override
  Object? eval(FormulaContext ctx) => _eval(ctx, array: false);

  Object? evalArray(FormulaContext ctx) => _eval(ctx, array: true);

  Object? _eval(FormulaContext ctx, {required bool array}) {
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
      final node = RangeNode(table);
      return array ? node.evalArray(ctx) : node.eval(ctx);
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
    if (found is SmlFormulaName) {
      if (FormulaFunctions.isLambdaDefinition(found.formula)) {
        return FormulaFunctions.namedLambda(found.formula, ctx);
      }
      final external = ExternalRangeNode.fromDefinition(found);
      if (external != null) return external.eval(ctx);
      return _scalar(found.formula, ctx);
    }
    found as SmlNamedRange;
    final SmlWorksheet? sheet = ctx.workbook.sheetByName(found.sheetName);
    if (sheet == null) {
      return ctx.error('#REF!');
    }
    if (found.range.isSingleCell) {
      return ctx.valueOf(found.range.start, onSheet: sheet);
    }
    final node = RangeNode(found.range, sheetName: found.sheetName);
    return array ? node.evalArray(ctx) : node.eval(ctx);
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

/// External references only read the values stored in the current workbook.
/// A missing entry cannot be distinguished from an uncached nonempty cell.
sealed class ExternalReferenceNode extends FormulaNode {
  ExternalReferenceNode(this.linkIndex, this.sheetName);

  final int linkIndex;
  final String sheetName;
  late final _sheetKey = sheetName.toLowerCase();

  Object cachedValue(SmlWorkbook book, SmlCellRef ref) {
    final value = book.externalCellValues[(linkIndex, _sheetKey, ref.a1)];
    if (value == null) {
      throw UnsupportedError('External cell has no stored value');
    }
    return value;
  }
}

/// A single cached cell in a linked workbook.
class ExternalCellNode extends ExternalReferenceNode {
  ExternalCellNode(super.linkIndex, super.sheetName, this.ref);

  final SmlCellRef ref;

  @override
  Object eval(FormulaContext ctx) => cachedValue(ctx.workbook, ref);
}

/// A bounded external rectangle. Preserve its shape for lookups and arrays.
class ExternalRangeNode extends ExternalReferenceNode {
  ExternalRangeNode(super.linkIndex, super.sheetName, this.range);

  final SmlRange range;

  // Relative names require an anchor that is not available here. Accept only
  // a single absolute rectangle, never a computed expression or another name.
  static final _absolute = RegExp(
    r'^\$[A-Za-z]{1,3}\$\d{1,7}:\$[A-Za-z]{1,3}\$\d{1,7}$',
  );

  static ExternalRangeNode? fromDefinition(SmlDefinedName? name) {
    if (name is! SmlFormulaName) return null;
    final raw = name.formula.trim();
    if (!raw.startsWith('[') && !raw.startsWith("'[")) return null;
    if (!_absolute.hasMatch(raw.substring(raw.lastIndexOf('!') + 1))) {
      return null;
    }
    final tokens = FormulaLexer(raw, strict: true).tokenize();
    if (tokens.length != 2 || tokens.first.kind != FormulaTokenKind.range) {
      return null;
    }
    final node = FormulaParser(tokens).parse();
    return node is ExternalRangeNode ? node : null;
  }

  @override
  FormulaSpill eval(FormulaContext ctx) {
    if (range.cellCount > ctx.workbook.externalCellValues.length) {
      throw UnsupportedError('Incomplete external range');
    }
    ctx.budget?.spendRange(range.cellCount);
    Object read(int col, int row) {
      ctx.budget?.spendEvaluation();
      return cachedValue(ctx.workbook, SmlCellRef(col, row));
    }

    return FormulaSpill([
      for (var row = range.minRow; row <= range.maxRow; row++)
        [
          for (var col = range.minCol; col <= range.maxCol; col++)
            read(col, row),
        ],
    ]);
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

  Object? evalArray(FormulaContext ctx) {
    final values = eval(ctx);
    if (values is! List<Object?>) return values;
    final width = range.maxCol - range.minCol + 1;
    return FormulaSpill([
      for (var start = 0; start < values.length; start += width)
        values.sublist(start, start + width),
    ]);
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

  Object sparseValues(FormulaContext ctx, {required bool numericOnly}) {
    final sheet = target(ctx.workbook, ctx.sheet);
    if (sheet == null) return ctx.error('#REF!');
    final refs = ctx.storedCellsInRowOrder(sheet, range);
    return [
      for (final ref in refs)
        if (ctx.valueOf(ref, onSheet: sheet) case final value?
            when !numericOnly || value is num || value is FormulaErrorValue)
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
  BinaryNode(
    this.op,
    this.left,
    this.right, {
    this.correctCancellation = false,
  });

  /// Applies Excel's near-zero correction for a cell's final addition or subtraction.
  final bool correctCancellation;

  /// op API.
  final String op;

  /// left API.
  final FormulaNode left;

  /// right API.
  final FormulaNode right;

  @override
  /// eval API.
  Object? eval(FormulaContext ctx) {
    final a = evaluateOperand(left, ctx);
    final b = evaluateOperand(right, ctx);
    return _combine(a, b, ctx);
  }

  Object? evalArray(FormulaContext ctx) => _combine(
    evaluateArrayOperand(left, ctx),
    evaluateArrayOperand(right, ctx),
    ctx,
  );

  Object? _combine(Object? a, Object? b, FormulaContext ctx) {
    if (a is! FormulaSpill && b is! FormulaSpill) {
      return _evalScalar(a, b, ctx);
    }
    final unsupported =
        FormulaErrorValue.unsupportedIn(a) ??
        FormulaErrorValue.unsupportedIn(b);
    if (unsupported != null) return unsupported;
    final leftRows = a is FormulaSpill
        ? a.rows
        : [
            [a],
          ];
    final rightRows = b is FormulaSpill
        ? b.rows
        : [
            [b],
          ];
    final leftWidth = leftRows.first.length;
    final rightWidth = rightRows.first.length;
    final height = math.max(leftRows.length, rightRows.length);
    final width = math.max(leftWidth, rightWidth);
    ctx
      ..budget?.spendRange(height * width)
      ..usedArray();
    Object? at(List<List<Object?>> rows, int columns, int r, int c) {
      final row = rows.length == 1 ? 0 : r;
      final column = columns == 1 ? 0 : c;
      return row < rows.length && column < columns
          ? rows[row][column]
          : ctx.error('#N/A');
    }

    return FormulaSpill([
      for (var r = 0; r < height; r++)
        [
          for (var c = 0; c < width; c++)
            _evalScalar(
              at(leftRows, leftWidth, r, c),
              at(rightRows, rightWidth, r, c),
              ctx,
              arrayComparison: true,
            ),
        ],
    ]);
  }

  Object? _evalScalar(
    Object? a,
    Object? b,
    FormulaContext ctx, {
    bool arrayComparison = false,
  }) {
    final unsupported =
        FormulaErrorValue.unsupportedIn(a) ??
        FormulaErrorValue.unsupportedIn(b);
    if (unsupported != null) return unsupported;
    if (a is FormulaErrorValue) return a;
    if (b is FormulaErrorValue) return b;
    if (op == '&') {
      return '${_str(a)}${_str(b)}';
    }
    // Numbers come before texts, even "1", and texts before logical values.
    if (const {'=', '<>', '<', '<=', '>', '>='}.contains(op) &&
        (arrayComparison || a is! List && b is! List)) {
      final cmp = _compareArrayOperands(a, b);
      return switch (op) {
        '=' => cmp == 0,
        '<>' => cmp != 0,
        '<' => cmp < 0,
        '<=' => cmp <= 0,
        '>' => cmp > 0,
        _ => cmp >= 0,
      };
    }
    final arithmetic = const {'+', '-', '*', '/', '^'}.contains(op);
    double? number(Object? value) =>
        arithmetic && value is String ? ctx.textNumber(value) : _num(value);
    final na = a == null && (arithmetic || b is! String) ? 0.0 : number(a);
    final nb = b == null && (arithmetic || a is! String) ? 0.0 : number(b);
    if (na == null || nb == null) {
      if (op == '=' || op == '<>') {
        final bool eq = _str(a) == _str(b);
        return op == '=' ? eq : !eq;
      }
      return ctx.error('#VALUE!');
    }
    if (!na.isFinite || !nb.isFinite) return ctx.error('#NUM!');
    return ctx.finiteScalar(switch (op) {
      '+' => _correctFinalCancellation(na, na + nb),
      '-' => _correctFinalCancellation(na, na - nb),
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

  double _correctFinalCancellation(double first, double result) {
    // Eight ulps can never reach two parts in 10^15 of a normal first
    // operand. Use that bound to skip the bit inspection on ordinary results.
    if (!correctCancellation ||
        result == 0 ||
        result.abs() >= first.abs() * 2e-15) {
      return result;
    }
    final bits = ByteData(8)..setFloat64(0, first);
    final exponent = (bits.getUint32(0) >> 20) & 0x7ff;
    // The biased exponent determines the binary64 ulp of the first operand.
    final eightUlps = math.pow(2.0, math.max(1, exponent) - 1072);
    return result.abs() < eightUlps ? 0.0 : result;
  }

  static int _compareArrayOperands(Object? a, Object? b) {
    Object blankAs(Object? other) => switch (other) {
      String() => '',
      bool() => false,
      _ => 0,
    };
    final first = a ?? blankAs(b);
    final second = b ?? blankAs(a);
    int order(Object value) => switch (value) {
      num() => 0,
      String() => 1,
      bool() => 2,
      _ => 3,
    };
    return switch ((first, second)) {
      (final num first, final num second) =>
        first == second ? 0 : first.compareTo(second),
      (final String first, final String second) => compareOfficeText(
        first,
        second,
      ),
      (final bool first, final bool second) =>
        first == second ? 0 : (first ? 1 : -1),
      _ => order(first).compareTo(order(second)),
    };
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
    return _each(evaluateOperand(expr, ctx), ctx);
  }

  Object? evalArray(FormulaContext ctx) =>
      _each(evaluateArrayOperand(expr, ctx), ctx);

  Object? _each(Object? value, FormulaContext ctx) {
    if (value is! FormulaSpill) return _evalScalar(value, ctx);
    ctx.usedArray();
    return FormulaSpill([
      for (final row in value.rows)
        [for (final item in row) _evalScalar(item, ctx)],
    ]);
  }

  Object? _evalScalar(Object? value, FormulaContext ctx) {
    final unsupported = FormulaErrorValue.unsupportedIn(value);
    if (unsupported != null) return unsupported;
    if (value is FormulaErrorValue) return value;
    // A plus sign changes nothing, not even a text.
    if (op == '+') return value;
    final n = switch (value) {
      null => 0.0,
      String() => ctx.textNumber(value),
      _ => _num(value),
    };
    return n == null ? ctx.error('#VALUE!') : ctx.finiteScalar(-n);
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

/// Invokes a formula expression that evaluates to an Excel LAMBDA.
class LambdaInvocationNode extends FormulaNode {
  /// Stores the callee and its unevaluated arguments.
  LambdaInvocationNode(this.callee, this.args);

  /// The expression supplying the LAMBDA.
  final FormulaNode callee;

  /// Call arguments, including any explicit omitted slots.
  final List<FormulaNode> args;

  @override
  Object? eval(FormulaContext ctx) =>
      FormulaFunctions.invokeLambda(callee.eval(ctx), args, ctx);
}

/// asFormulaNumber helper.
double? asFormulaNumber(Object? v) => _num(v);

/// flattenNumbers helper.
List<double> flattenNumbers(Object? v) {
  /// out API.
  final List<double> out = <double>[];

  /// walk API.
  void walk(Object? x) {
    if (x is FormulaSpill) x = x.rows;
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
    if (x is FormulaSpill) x = x.rows;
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
    final number = double.tryParse(v);
    return number != null && number.isFinite ? number : null;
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
