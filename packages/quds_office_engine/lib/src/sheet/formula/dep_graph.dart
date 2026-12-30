import '../model/sml_analysis.dart';
import '../model/sml_workbook.dart';
import 'formula_ast.dart';
import 'formula_eval.dart';
import 'formula_functions.dart';
import 'formula_spill_placement.dart';
import 'formula_tables.dart';

/// Dependency-aware recalculation with typed results and runtime cycle checks.
class FormulaDepGraph {
  /// FormulaDepGraph API.
  FormulaDepGraph(this.workbook);

  /// Maximum cells one formula may add to the dependency graph.
  ///
  /// Larger dense ranges keep their imported cache. Whole-row and whole-column
  /// references supported by sparse aggregates use the runtime resolver instead.
  static const int maxDependencyCells = 1000000;

  /// workbook API.
  final SmlWorkbook workbook;
  final Map<String, Set<String>> _deps = <String, Set<String>>{};
  final Set<String> _unmodeledDependencies = <String>{};
  final Set<String> _spillCandidates = <String>{};

  /// circular API.
  final Set<String> circular = <String>{};

  /// rebuild API.
  void rebuild() {
    _deps.clear();
    _unmodeledDependencies.clear();
    _spillCandidates.clear();
    circular.clear();
    final externalScan = FormulaBudget();
    for (final SmlWorksheet sheet in workbook.sheets) {
      for (final SmlCell cell in sheet.allCells) {
        if (cell.formula == null || cell.formula!.isEmpty) {
          continue;
        }
        final String key = _key(sheet, cell.ref);
        final dependencies = _collect(
          cell.formula!,
          sheet,
          cell.ref,
          key,
          externalScan,
        );
        if (cell.spillRange != null) _spillCandidates.add(key);
        _deps[key] = dependencies ?? <String>{};
        if (dependencies == null) _unmodeledDependencies.add(key);
      }
    }
  }

  /// Recalculates in evaluation order. Returns the formula cells visited.
  ///
  /// When [keepCachedOnUnsupported] is true, a formula this engine cannot
  /// evaluate (`#NAME?` for an unknown function, `#ERROR!` for unsupported
  /// reference syntax or incomplete parsing) keeps its imported value and type.
  /// An incomplete dependency set can retain the code of a typed native error
  /// even in strict mode. It remains unsupported during evaluation. A
  /// dependent never receives an unchecked successful cached value.
  /// Dynamic references use this same resolver and cycle detector.
  List<String> recalculate({
    bool keepCachedOnUnsupported = true,
    FormulaBudget? budget,
  }) {
    rebuild();
    final List<String> order = <String>[];
    final List<String> path = <String>[];
    final Map<String, int> visiting = <String, int>{};
    final Map<String, Object?> results = <String, Object?>{};
    final FormulaBudget runBudget = budget ?? FormulaBudget();
    final placements = {
      for (final sheet in workbook.sheets) sheet: FormulaSpillPlacement(sheet),
    };
    final arrays = <String, FormulaSpill>{};
    final arrayIfNa = <String>{};

    late Object? Function(SmlWorksheet, SmlCellRef) evaluateCell;

    Object? spillAt(SmlWorksheet sheet, SmlCellRef ref) {
      evaluateCell(sheet, ref);
      return arrays[_key(sheet, ref)] ?? const FormulaErrorValue('#REF!');
    }

    evaluateCell = (SmlWorksheet sheet, SmlCellRef ref) {
      final key = _key(sheet, ref);
      if (results.containsKey(key)) return results[key];
      final placement = placements[sheet]!;
      if (placement.hasValue(ref)) return placement.valueAt(ref);
      final cell = sheet.cellOrNull(ref);
      if (cell == null) return null;
      if (cell.formula == null || cell.formula!.isEmpty) {
        final owner = cell.spillAnchor;
        if (owner != null) {
          final anchor = evaluateCell(sheet, owner);
          if (placement.hasValue(ref)) return placement.valueAt(ref);
          // Keep the imported cache only when the producer itself stays opaque.
          if (anchor is! FormulaErrorValue || !anchor.isUnsupported) {
            return null;
          }
        }
        final value = cell.value;
        return cell.type == SmlCellType.error && value is String
            ? FormulaErrorValue(value)
            : value;
      }
      final cycleStart = visiting[key];
      if (cycleStart != null) {
        circular.addAll(path.skip(cycleStart));
        return const FormulaErrorValue('#CIRC!');
      }
      visiting[key] = path.length;
      path.add(key);
      Object? result;
      try {
        if (_unmodeledDependencies.contains(key)) {
          result = _unmodeledResult(cell);
        } else {
          final context = FormulaContext(
            workbook: workbook,
            sheet: sheet,
            origin: ref,
            resolveCell: evaluateCell,
            resolveSpill: spillAt,
            budget: runBudget,
          );
          result = evaluateFormulaForCache(cell.formula!, context);
          if (context.evaluatedArray) arrayIfNa.add(key);
        }
        result = FormulaErrorValue.unsupportedIn(result) ?? result;
        // An IFERROR inside a cycle cannot turn a participant's recursion
        // error into a plausible value. A non-cyclic dependent may handle it.
        if (circular.contains(key)) {
          result = const FormulaErrorValue('#CIRC!');
        }
      } finally {
        visiting.remove(key);
        path.removeLast();
      }
      if (!(keepCachedOnUnsupported &&
          result is FormulaErrorValue &&
          result.isUnsupported &&
          cell.value != null)) {
        final array = result;
        result = placement.stage(ref, result);
        if (array is FormulaSpill && placement.hasSpill(ref)) {
          arrays[key] = array;
        }
      }
      results[key] = result;
      order.add(key);
      return result;
    };

    // Place potential spill producers before scalar consumers of spill cells.
    for (final key in _spillCandidates) {
      final (sheet, ref) = _parse(key);
      evaluateCell(sheet, ref);
    }
    for (final key in _deps.keys) {
      final (sheet, ref) = _parse(key);
      evaluateCell(sheet, ref);
    }

    // Keep original caches intact during evaluation. Traversal order can never
    // turn a retained unsupported result into fresh input for another formula.
    for (final key in order) {
      final (sheet, ref) = _parse(key);
      final cell = sheet.cell(ref);
      final result = results[key];
      if (keepCachedOnUnsupported &&
          result is FormulaErrorValue &&
          result.isUnsupported &&
          cell.value != null) {
        continue;
      }
      placements[sheet]!.writeChildren(cell);
      if (arrayIfNa.contains(key)) {
        cell.arrayMode = (formula: cell.formula!, scalar: false);
      }
      cell.value = FormulaErrorValue.unwrap(result);
      cell.type = result is FormulaErrorValue
          ? SmlCellType.error
          : result is String
          ? SmlCellType.string
          : SmlCellType.formula;
    }
    return order;
  }

  static FormulaErrorValue _unmodeledResult(SmlCell cell) {
    final value = cell.value;
    final code =
        cell.type == SmlCellType.error &&
            FormulaEvaluator.isNativeErrorCode(value)
        ? value as String
        : '#ERROR! Unmodeled formula dependencies';
    return FormulaErrorValue(code, isUnsupported: true);
  }

  Set<String>? _collect(
    String formula,
    SmlWorksheet sheet,
    SmlCellRef ref,
    String key,
    FormulaBudget externalScan,
  ) {
    final Set<String> out = <String>{};
    var tooLarge = false;
    void walk(FormulaNode node, [Set<String> bindings = const {}]) {
      if (tooLarge) return;
      switch (node) {
        case ExternalCellNode():
          // A complete stored value is a constant. A missing one makes the
          // dependency set incomplete, so the parent keeps its saved result.
          node.cachedValue(workbook, node.ref);
        case ExternalRangeNode(:final range):
          // Check completeness without building an array or adding local edges.
          // Otherwise a local cycle could override an unavailable saved result.
          if (range.cellCount > workbook.externalCellValues.length ||
              range.cellCount > maxDependencyCells) {
            tooLarge = true;
            return;
          }
          externalScan.spendRange(range.cellCount);
          for (final ref in range.cells) {
            node.cachedValue(workbook, ref);
          }
        case CellNode(:final SmlCellRef ref, :final String? sheetName):
          final SmlWorksheet? target = sheetName == null
              ? sheet
              : workbook.sheetByName(sheetName);
          if (target != null) out.add(_key(target, ref));
        case RangeNode(:final SmlRange range, :final String? sheetName):
          final SmlWorksheet? target = sheetName == null
              ? sheet
              : workbook.sheetByName(sheetName);
          if (target != null) {
            final int cells =
                (range.maxCol - range.minCol + 1) *
                (range.maxRow - range.minRow + 1);
            if (cells > maxDependencyCells) {
              tooLarge = true;
              return;
            }
            for (final SmlCellRef ref in range.cells) {
              out.add(_key(target, ref));
            }
          }
        case WholeAxisRangeNode():
          // Sparse aggregates visit stored cells through the evaluation resolver.
          // That resolver evaluates dependencies and detects cycles as the
          // range is visited without adding a dense rectangle to the graph.
          break;
        case BinaryNode(:final FormulaNode left, :final FormulaNode right):
          walk(left, bindings);
          walk(right, bindings);
        case UnaryNode(:final FormulaNode expr):
          walk(expr, bindings);
        case LambdaInvocationNode(:final callee, :final args):
          walk(callee, bindings);
          for (final arg in args) {
            walk(arg, bindings);
          }
        case CallNode(:final String name, :final List<FormulaNode> args):
          final function = FormulaFunctions.stripFutureFunctionPrefix(name);
          if (function == 'LAMBDA' && args.isNotEmpty) {
            final local = {...bindings};
            for (final parameter in args.take(args.length - 1)) {
              if (parameter is NamedRangeNode && parameter.sheetName == null) {
                local.add(parameter.name.toUpperCase());
              }
            }
            walk(args.last, local);
            break;
          }
          if (bindings.contains(
                FormulaFunctions.lambdaParameterName(function),
              ) ||
              workbook.formulaNames.any(
                (item) =>
                    item.name.toUpperCase() == function &&
                    FormulaFunctions.isLambdaDefinition(item.formula),
              )) {
            // A runtime-resolved callable can return an array.
            _spillCandidates.add(key);
          }
          if (function == 'IF' && args.isNotEmpty) {
            if (args.first case LiteralNode(value: final bool condition)) {
              // A constant predicate has one reachable branch. Opaque names in
              // the unused branch cannot discard the selected branch's deps.
              final selected = condition ? 1 : 2;
              if (args.length > selected) walk(args[selected], bindings);
              break;
            }
          }
          if ((function == 'IFERROR' || function == 'IFNA') &&
              args.isNotEmpty &&
              args.first is LiteralNode) {
            final value = (args.first as LiteralNode).value;
            // Quoted error spellings are ordinary text and don't select the
            // fallback. Error literals and arrays still need a full walk.
            if (value is! FormulaErrorValue && value is! FormulaSpill) break;
          }
          if (function == 'LET' && args.length >= 3 && args.length.isOdd) {
            final local = {...bindings};
            for (var i = 0; i < args.length - 1; i += 2) {
              walk(args[i + 1], local);
              final binding = args[i];
              if (binding is NamedRangeNode && binding.sheetName == null) {
                local.add(binding.name.toUpperCase());
              }
            }
            walk(args.last, local);
            break;
          }
          final sparseConditional =
              FormulaFunctions.conditionalUsesSparseRanges(function, args);
          for (final (index, arg) in args.indexed) {
            // An explicit range may match a whole column's shape. The same
            // sparse resolver reads both, so skip dense dependency expansion.
            if (sparseConditional &&
                FormulaFunctions.conditionalRangeArgument(function, index) &&
                arg is RangeNode) {
              continue;
            }
            if (FormulaFunctions.usesLazyLookupRange(function, index) &&
                (arg is RangeNode ||
                    (arg is NamedRangeNode &&
                        arg.resolve(workbook, sheet) is SmlNamedRange))) {
              continue;
            }
            walk(arg, bindings);
          }
        case LiteralNode() || ValueNode():
          break;
        case NamedRangeNode():
          if (node.sheetName == null &&
              bindings.contains(node.name.toUpperCase())) {
            break;
          }
          final named = node.resolve(workbook, sheet);
          final external = ExternalRangeNode.fromDefinition(named);
          if (external != null) {
            _spillCandidates.add(key);
            walk(external, bindings);
            break;
          }
          if (named is! SmlNamedRange) {
            if (named is SmlFormulaName || node.sheetName != null) {
              // Validate only scalar/opaque definitions. An unsupported name
              // means the whole expression must keep its authored cache, not
              // acquire partial dependencies that could manufacture a cycle.
              node.eval(
                FormulaContext(
                  workbook: workbook,
                  sheet: sheet,
                  origin: const SmlCellRef(0, 0),
                ),
              );
            }
            break;
          }
          final target = workbook.sheetByName(named.sheetName);
          if (target != null) {
            for (final SmlCellRef ref in named.range.cells) {
              out.add(_key(target, ref));
            }
          }
      }
    }

    try {
      final node = parseFormula(
        FormulaTables.expand(formula, workbook, sheet, ref),
      );
      if (FormulaFunctions.mayUseArrays(node)) _spillCandidates.add(key);
      walk(node);
    } on Object {
      // Never calculate against an incomplete dependency set. In particular,
      // a dynamic conditional containing an opaque name remains a cache
      // fallback even if direct scalar evaluation can choose another branch.
      return null;
    }
    return out;
  }

  static String _key(SmlWorksheet sheet, SmlCellRef ref) =>
      '${sheet.name}!${ref.a1}';

  (SmlWorksheet, SmlCellRef) _parse(String key) {
    final int bang = key.lastIndexOf('!');
    final SmlWorksheet sheet =
        workbook.sheetByName(key.substring(0, bang)) ?? workbook.firstSheet;
    return (sheet, SmlCellRef.parse(key.substring(bang + 1)));
  }
}
