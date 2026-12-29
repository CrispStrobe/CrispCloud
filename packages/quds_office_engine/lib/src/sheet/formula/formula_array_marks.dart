import '../model/sml_workbook.dart';

final _intrinsicDynamicFormula = RegExp(
  r'^=?\s*(?:\(\s*)*(?:_xlfn\.)?(?:_xlws\.)?'
  r'(?:BYCOL|BYROW|CHOOSECOLS|CHOOSEROWS|DROP|EXPAND|FILTER|FREQUENCY|HSTACK|'
  r'MAKEARRAY|MAP|MINVERSE|MMULT|MODE\.MULT|MUNIT|RANDARRAY|SCAN|SEQUENCE|SORT|SORTBY|'
  r'TAKE|TEXTSPLIT|TOCOL|TOROW|TRIMRANGE|UNIQUE|VSTACK|WRAPCOLS|WRAPROWS)\s*\(',
  caseSensitive: false,
);

final _ifNaCall = RegExp(
  r'(?:^|[^A-Z0-9._])(?:_xlfn\.)?IFNA\s*\(',
  caseSensitive: false,
);

/// Ranges, or names that can stand for one: in a formula without a mark for
/// arrays, these give the value beside the formula where one is needed.
final _rangeOrName = RegExp(
  r':|(?:^|[^\w.$!"])(?!(?:TRUE|FALSE)\b)(?:[\p{L}_]{4}|[\p{L}]+_)[\w.]*(?![\w.]*\s*[(!])',
  caseSensitive: false,
  unicode: true,
);

/// Whether [formula] takes one value where it can meet several. Files mark the
/// formulas that calculate with each of them, and this is for the others.
bool mayTakeOneValue(String formula) =>
    _ifNaCall.hasMatch(formula) || _rangeOrName.hasMatch(formula);

/// The cells that the formula of [cell] fills, if it calculates with arrays.
SmlRange? dynamicArrayRange(SmlCell cell) {
  final formula = cell.formula;
  if (formula == null || formula.isEmpty) return null;
  if (cell.currentSpillRange case final range?) return range;
  if (_intrinsicDynamicFormula.hasMatch(formula) ||
      cell.blockedSpillSize != null ||
      (cell.arrayMode == (formula: formula, scalar: false) &&
          cell.importedSingleCellArray?.formula != formula)) {
    return SmlRange(cell.ref, cell.ref);
  }
  return null;
}
