import '../formula/formula_ast.dart';
import '../formula/formula_eval.dart';
import '../formula/formula_refs.dart';
import 'sml_analysis.dart';
import 'sml_workbook.dart';

/// Checks input against the data validation of a sheet. Unlike
/// [SmlDataValidation.accepts], it knows the workbook, so lists, limits and
/// rules may be references, names and formulas.
///
/// What cannot be calculated here is accepted: nobody should be kept from
/// typing a value because of a rule that this program does not understand.
class SmlValidationCheck {
  const SmlValidationCheck(this.workbook, this.sheet);

  final SmlWorkbook workbook;
  final SmlWorksheet sheet;

  static const _maxItems = 10000;

  /// The first rule that [cell] would break with [value], which was typed as
  /// [text]. Null if there is none. Whether it only warns is up to the caller:
  /// see [SmlDataValidation.errorStyle] and
  /// [SmlDataValidation.showErrorMessage].
  SmlDataValidation? broken(SmlCellRef cell, Object? value, String text) {
    for (final rule in sheet.activeValidations) {
      if (rule.range.containsRef(cell) && !accepts(rule, cell, value, text)) {
        return rule;
      }
    }
    return null;
  }

  /// Whether [rule] lets [cell] have [value], which was typed as [text].
  bool accepts(
    SmlDataValidation rule,
    SmlCellRef cell,
    Object? value,
    String text,
  ) {
    if (value == null || value == '') return rule.allowBlank;
    final number = value is num
        ? value.toDouble()
        : value is String
        ? double.tryParse(value)
        : null;
    switch (rule.kind) {
      case SmlValidationKind.any:
        return true;
      case SmlValidationKind.list:
        final items = _items(rule, cell);
        if (items == null) return true;
        final typed = {'$value'.toLowerCase(), text.trim().toLowerCase()};
        return items.any(
          (item) =>
              item.value is num && number != null && item.value == number ||
              typed.contains('${item.value}'.toLowerCase()),
        );
      case SmlValidationKind.whole:
        return number != null &&
            number == number.truncateToDouble() &&
            _within(rule, cell, value, number);
      case SmlValidationKind.decimal || SmlValidationKind.time:
        return number != null && _within(rule, cell, value, number);
      case SmlValidationKind.date:
        final day = number ?? SmlDataValidation.dateSerial('$value');
        return day != null && _within(rule, cell, value, day);
      case SmlValidationKind.textLength:
        return _within(rule, cell, value, '$value'.length.toDouble());
      case SmlValidationKind.custom:
        final formula = rule.formula1.trim();
        if (formula.isEmpty) return true;
        return switch (_evaluate(rule, formula, cell, value)) {
          final bool result => result,
          final num result => result != 0,
          _ => true,
        };
    }
  }

  /// What the list of [rule] offers in [cell], as [label] shows the cells that
  /// it comes from.
  List<String> items(
    SmlDataValidation rule,
    SmlCellRef cell, {
    String Function(SmlCell cell)? label,
  }) => {
    for (final item in _items(rule, cell) ?? const <_Item>[])
      item.cell != null && label != null
          ? label(item.cell!)
          : _text(item.value),
  }.where((text) => text.isNotEmpty).toList();

  static String _text(Object? value) => switch (value) {
    final double number when number == number.truncateToDouble() =>
      number.toStringAsFixed(0),
    _ => '${value ?? ''}',
  };

  /// Null if the source of the list cannot be read.
  List<_Item>? _items(SmlDataValidation rule, SmlCellRef cell) {
    if (rule.kind != SmlValidationKind.list) return const [];
    final source = rule.formula1.trim();
    if (!rule.hasListFormula) {
      return [for (final item in rule.listItems) (value: item, cell: null)];
    }
    try {
      final formula = _formulaAt(rule, source, cell);
      var node = parseFormula(formula);
      if (node is NamedRangeNode) {
        if (node.resolve(workbook, sheet) case final SmlNamedRange name) {
          node = RangeNode(name.range, sheetName: name.sheetName);
        }
      }
      if (node case RangeNode(:final range, :final sheetName)) {
        final from = sheetName == null
            ? sheet
            : workbook.sheetByName(sheetName);
        if (from == null) return null;
        // Whole columns are common, and mostly empty.
        final cells =
            FormulaContext.scanStoredCells(from, range, () {}).toList()
              ..sort((a, b) {
                final row = a.row.compareTo(b.row);
                return row == 0 ? a.col.compareTo(b.col) : row;
              });
        return [
          for (final ref in cells.take(_maxItems))
            if (from.cellOrNull(ref) case final found?)
              (
                value: FormulaEvaluator.evaluateCell(workbook, from, found),
                cell: found,
              ),
        ];
      }
      final result = _run(formula, cell);
      if (result == null || FormulaEvaluator.hasErrorSpelling(result)) {
        return null;
      }
      return [
        for (final value in _flat(result).take(_maxItems))
          if (value != null) (value: value, cell: null),
      ];
    } on Object {
      return null;
    }
  }

  static Iterable<Object?> _flat(Object? value) sync* {
    if (value is FormulaSpill) value = value.rows;
    if (value is Iterable) {
      for (final part in value) {
        yield* _flat(part);
      }
    } else {
      yield value;
    }
  }

  bool _within(
    SmlDataValidation rule,
    SmlCellRef cell,
    Object? value,
    double number,
  ) {
    // A limit that cannot be calculated limits nothing.
    double? limit(String formula) {
      if (formula.trim().isEmpty) return null;
      final plain =
          double.tryParse(formula.trim()) ??
          (rule.kind == SmlValidationKind.date
              ? SmlDataValidation.dateSerial(formula)
              : null);
      if (plain != null) return plain;
      final result = _evaluate(rule, formula, cell, value);
      return result is num ? result.toDouble() : null;
    }

    final first = limit(rule.formula1);
    final second = limit(rule.formula2);
    final needsBoth = rule.operator == SmlValidationOperator.notBetween;
    if (first == null && rule.operator != SmlValidationOperator.between ||
        needsBoth && second == null) {
      return true;
    }
    return rule.inBounds(number, first, second);
  }

  Object? _evaluate(
    SmlDataValidation rule,
    String formula,
    SmlCellRef cell,
    Object? value,
  ) {
    try {
      final result = _run(
        _formulaAt(rule, formula, cell),
        cell,
        value: (value,),
      );
      return result is FormulaSpill
          ? result.rows.firstOrNull?.firstOrNull
          : result;
    } on Object {
      return null;
    }
  }

  /// A rule is written for the first cell of its range.
  static String _formulaAt(
    SmlDataValidation rule,
    String formula,
    SmlCellRef cell,
  ) => FormulaRefShift.shift(
    formula.startsWith('=') ? formula.substring(1) : formula,
    rows: cell.row - rule.range.minRow,
    columns: cell.col - rule.range.minCol,
  );

  /// The result of [formula] in [cell], as if it had [value] already.
  Object? _run(String formula, SmlCellRef cell, {(Object?,)? value}) =>
      evaluateFormula(
        formula,
        FormulaContext(
          workbook: workbook,
          sheet: sheet,
          origin: cell,
          resolveCell: value == null
              ? null
              : (on, ref) {
                  if (identical(on, sheet) &&
                      ref.row == cell.row &&
                      ref.col == cell.col) {
                    return value.$1;
                  }
                  final found = on.cellOrNull(ref);
                  return found == null
                      ? null
                      : FormulaEvaluator.evaluateCell(workbook, on, found);
                },
        ),
      );
}

typedef _Item = ({Object? value, SmlCell? cell});
