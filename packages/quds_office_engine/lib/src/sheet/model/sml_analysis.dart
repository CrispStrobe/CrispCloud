import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../office/office_collation.dart';
import '../formula/formula_refs.dart';
import 'sml_conditional_format.dart';
import 'sml_workbook.dart';

export 'sml_pivot.dart';
export 'sml_table.dart';

/// A defined name and its owner. [localSheetId] is a zero-based worksheet
/// index, not the worksheet's OOXML sheetId. Null denotes workbook scope.
abstract class SmlDefinedName {
  SmlDefinedName({
    required this.name,
    this.localSheetId,
    Map<String, String>? attributes,
  }) : attributes = attributes ?? <String, String>{};

  String name;
  int? localSheetId;

  /// Native metadata such as hidden/comment, excluding name and localSheetId.
  final Map<String, String> attributes;
  String get formula;
}

/// An absolute cell/range definition editable by the compact spreadsheet model.
class SmlNamedRange extends SmlDefinedName {
  /// SmlNamedRange API.
  SmlNamedRange({
    required super.name,
    required this.sheetName,
    required this.range,
    super.localSheetId,
    super.attributes,
  });

  /// sheetName API.
  String sheetName;

  /// range API.
  SmlRange range;

  /// a1 API.
  String get a1 => '${range.start.a1}:${range.end.a1}';

  @override
  String get formula {
    String absolute(SmlCellRef cell) => cell.a1.replaceFirstMapped(
      RegExp(r'^([A-Z]+)(\d+)$'),
      (match) => '\$${match[1]}\$${match[2]}',
    );
    final first = absolute(range.start);
    final ref = range.isSingleCell ? first : '$first:${absolute(range.end)}';
    return "'${sheetName.replaceAll("'", "''")}'!$ref";
  }
}

/// Retains native scalar or unmodeled definitions without pretending they are
/// ordinary cell ranges. Scalars and workbook lambdas can be evaluated.
class SmlFormulaName extends SmlDefinedName {
  SmlFormulaName({
    required super.name,
    required this.formula,
    super.localSheetId,
    super.attributes,
  });

  @override
  String formula;
}

/// How a cell value is validated.
enum SmlValidationKind {
  list,
  whole,
  decimal,
  date,
  textLength,
  custom,
  time,

  /// Everything is allowed. Such a rule only has a message for the cell.
  any,
}

/// Comparison operator used by non-list data validations.
enum SmlValidationOperator {
  between,
  notBetween,
  equal,
  notEqual,
  greaterThan,
  lessThan,
  greaterThanOrEqual,
  lessThanOrEqual,
}

/// Data-validation rule on a range.
class SmlDataValidation {
  /// SmlDataValidation API.
  SmlDataValidation({
    required this.range,
    required this.kind,
    this.formula1 = '',
    this.formula2 = '',
    this.operator = SmlValidationOperator.between,
    this.allowBlank = true,
    this.promptTitle = '',
    this.prompt = '',
    this.errorTitle = '',
    this.error = '',
    this.errorStyle = 'stop',
    this.showInputMessage,
    this.showErrorMessage,
    this.listSourceRange,
    this.listSourceSheet,
  });

  /// This rule for another range, or with other formulas.
  SmlDataValidation copyWith({
    SmlRange? range,
    String? formula1,
    String? formula2,
  }) => SmlDataValidation(
    range: range ?? this.range,
    kind: kind,
    formula1: formula1 ?? this.formula1,
    formula2: formula2 ?? this.formula2,
    operator: operator,
    allowBlank: allowBlank,
    promptTitle: promptTitle,
    prompt: prompt,
    errorTitle: errorTitle,
    error: error,
    errorStyle: errorStyle,
    showInputMessage: showInputMessage,
    showErrorMessage: showErrorMessage,
    listSourceRange: listSourceRange,
    listSourceSheet: listSourceSheet,
  );

  /// range API.
  SmlRange range;

  /// kind API.
  SmlValidationKind kind;

  /// formula1 API.
  String formula1;

  /// formula2 API.
  String formula2;

  /// operator API.
  SmlValidationOperator operator;

  /// allowBlank API.
  bool allowBlank;

  /// Input-message title.
  String promptTitle;

  /// Input-message text.
  String prompt;

  /// errorTitle API.
  String errorTitle;

  /// error API.
  String error;

  /// Excel error style: stop, warning or information.
  String errorStyle;

  /// Native XLSX input-message visibility, when explicitly configured.
  bool? showInputMessage;

  /// Native XLSX error-alert visibility, when explicitly configured.
  bool? showErrorMessage;

  /// Optional range-backed list source retained for native ODF links.
  SmlRange? listSourceRange;

  /// Optional worksheet name for [listSourceRange].
  String? listSourceSheet;

  /// Whether the items of the list come from cells, a name or a formula. Those
  /// have to be looked up with `SmlValidationCheck`.
  bool get hasListFormula {
    final source = formula1.trim();
    return kind == SmlValidationKind.list &&
        (source.startsWith('=') || listReference.hasMatch(source));
  }

  /// A reference to cells, as a list may have it without an equals sign.
  static final listReference = RegExp(
    r"^=?(?:(?:'(?:[^']|'')+'|[A-Za-z_][A-Za-z0-9_.]*)!)?"
    r'\$?[A-Za-z]{1,3}\$?[0-9]{1,7}(?::\$?[A-Za-z]{1,3}\$?[0-9]{1,7})?$',
  );

  /// Whether a broken rule only warns, and the value may be kept.
  bool get onlyWarns =>
      showErrorMessage == false ||
      errorStyle == 'warning' ||
      errorStyle == 'information';

  /// listItems API.
  List<String> get listItems {
    if (kind != SmlValidationKind.list) {
      return const <String>[];
    }
    var source = formula1.trim();
    if (source.length >= 2 && source.startsWith('"') && source.endsWith('"')) {
      source = source.substring(1, source.length - 1).replaceAll('""', '"');
    }
    return source
        .split(RegExp(r'[,،]'))
        .map((String item) => item.trim())
        .where((String item) => item.isNotEmpty)
        .toList();
  }

  /// accepts API.
  bool accepts(String raw) {
    if (raw.isEmpty) {
      return allowBlank;
    }
    switch (kind) {
      case SmlValidationKind.list:
        return listItems.any(
          (String item) => item.toLowerCase() == raw.toLowerCase(),
        );
      case SmlValidationKind.whole:
        final double? n = double.tryParse(raw);
        return n != null && n == n.truncateToDouble() && _inNumericBounds(n);
      case SmlValidationKind.decimal || SmlValidationKind.time:
        final double? n = double.tryParse(raw);
        return n != null && _inNumericBounds(n);
      case SmlValidationKind.date:
        final value = dateSerial(raw);
        final lower = dateSerial(formula1);
        final upper = dateSerial(formula2);
        return value != null && inBounds(value, lower, upper);
      case SmlValidationKind.textLength:
        return _inNumericBounds(raw.length.toDouble());
      case SmlValidationKind.custom || SmlValidationKind.any:
        return true;
    }
  }

  bool _inNumericBounds(double value) {
    final lower = double.tryParse(formula1);
    final upper = double.tryParse(formula2);
    return inBounds(value, lower, upper);
  }

  /// Whether [value] keeps to the limits as [operator] says.
  bool inBounds(double value, double? lower, double? upper) {
    switch (operator) {
      case SmlValidationOperator.between:
        return (lower == null || value >= lower) &&
            (upper == null || value <= upper);
      case SmlValidationOperator.notBetween:
        return (lower == null || value < lower) ||
            (upper == null || value > upper);
      case SmlValidationOperator.equal:
        return lower != null && value == lower;
      case SmlValidationOperator.notEqual:
        return lower != null && value != lower;
      case SmlValidationOperator.greaterThan:
        return lower != null && value > lower;
      case SmlValidationOperator.lessThan:
        return lower != null && value < lower;
      case SmlValidationOperator.greaterThanOrEqual:
        return lower != null && value >= lower;
      case SmlValidationOperator.lessThanOrEqual:
        return lower != null && value <= lower;
    }
  }

  /// The number of the day that [raw] names as `2026-12-28`.
  static double? dateSerial(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final serial = double.tryParse(text);
    if (serial != null) return serial;
    final match = RegExp(
      r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:[T ].*)?$',
    ).firstMatch(text);
    if (match == null) return null;
    try {
      final date = DateTime.utc(
        int.parse(match.group(1)!),
        int.parse(match.group(2)!),
        int.parse(match.group(3)!),
      );
      return date.difference(DateTime.utc(1899, 12, 30)).inMilliseconds /
          86400000;
    } on ArgumentError {
      return null;
    }
  }
}

/// Conditional format kinds hosts can paint.
enum SmlConditionalKind {
  greaterThan,
  greaterOrEqual,
  lessThan,
  lessOrEqual,
  equal,
  notEqual,
  between,
  notBetween,
  duplicate,
  contains,
  beginsWith,
  endsWith,
  containsBlanks,
  notContainsBlanks,
  top,
  bottom,
  topPercent,
  bottomPercent,
  aboveAverage,
  belowAverage,

  /// A calendar-relative date rule. [SmlConditionalRule.formula] holds the
  /// OOXML token such as `today`, `lastWeek` or `nextMonth`.
  timePeriod,

  /// A native formula predicate, evaluated within the supported bounded
  /// conditional-formula subset and retained in full for interchange.
  expression,

  /// Continuous color scale over the numeric cells in the range.
  colorScale,

  /// Proportional bar over the numeric cells in the range.
  dataBar,

  /// Bucketed icon marker over the numeric cells in the range.
  iconSet,
}

/// One threshold/color stop in an ODF/XLSX color scale.
class SmlColorScaleStop {
  /// SmlColorScaleStop API.
  const SmlColorScaleStop({
    required this.type,
    this.value = 0,
    required this.colorRgb,
  });

  /// ODF/XLSX threshold kind.
  final String type;

  /// Threshold value for number/percent/percentile stops.
  final double value;

  /// Six-digit RGB color without alpha.
  final String colorRgb;

  /// Resolves this threshold against ascending numeric values in the rule's
  /// range. Percent uses the whole min/max interval; percentile interpolates
  /// between adjacent observations. Unsupported or invalid bounds do not match.
  double? resolveThreshold(List<double> sortedValues) {
    if (sortedValues.isEmpty) return null;
    final minimum = sortedValues.first;
    final maximum = sortedValues.last;
    if (!minimum.isFinite || !maximum.isFinite) return null;
    switch (type) {
      case 'minimum':
      case 'min':
        return minimum;
      case 'maximum':
      case 'max':
        return maximum;
      case 'number':
      case 'num':
        return value.isFinite ? value : null;
      case 'percent':
      case 'percentile':
        if (!value.isFinite || value < 0 || value > 100) return null;
        final fraction = value / 100;
        final double result;
        if (type == 'percent') {
          result = minimum * (1 - fraction) + maximum * fraction;
        } else {
          final position = (sortedValues.length - 1) * fraction;
          final lower = position.floor();
          final upper = position.ceil();
          final weight = position - lower;
          result =
              sortedValues[lower] * (1 - weight) + sortedValues[upper] * weight;
        }
        return result.isFinite ? result : null;
      default:
        return null;
    }
  }
}

/// One conditional-format rule.
class SmlConditionalRule {
  /// SmlConditionalRule API.
  SmlConditionalRule({
    required this.range,
    List<SmlRange> additionalRanges = const [],
    required this.kind,
    this.formula = '',
    this.formula2 = '',
    this.fillRgb = 'FFF2CC',
    this.fontRgb = '',
    this.rank = 10,
    List<SmlColorScaleStop>? colorScaleStops,
    this.dataBarColor = '638EC6',
    this.iconSetType = '3TrafficLights1',
    this.priority,
    this.stopIfTrue = false,
    this.useCombinedFormulaAnchor = false,
    this.importedTextCriterion,
    this.dxfId,
  }) : additionalRanges = List.unmodifiable(additionalRanges),
       colorScaleStops = colorScaleStops ?? <SmlColorScaleStop>[];

  /// This rule for other [ranges], and with the formulas for them.
  SmlConditionalRule copyWith({
    required List<SmlRange> ranges,
    required String formula,
    required String formula2,
  }) => SmlConditionalRule(
    range: ranges.first,
    additionalRanges: ranges.skip(1).toList(),
    kind: kind,
    formula: formula,
    formula2: formula2,
    fillRgb: fillRgb,
    fontRgb: fontRgb,
    rank: rank,
    colorScaleStops: colorScaleStops,
    dataBarColor: dataBarColor,
    iconSetType: iconSetType,
    priority: priority,
    stopIfTrue: stopIfTrue,
    useCombinedFormulaAnchor: useCombinedFormulaAnchor,
    importedTextCriterion: importedTextCriterion,
    dxfId: dxfId,
  );

  /// First target in workbook order.
  SmlRange range;

  /// Remaining targets in workbook order.
  final List<SmlRange> additionalRanges;

  /// All target areas in workbook order.
  Iterable<SmlRange> get ranges sync* {
    yield range;
    yield* additionalRanges;
  }

  /// Whether this rule's formula starts at the bounds of all target areas.
  final bool useCombinedFormulaAnchor;

  /// Formula origin for legacy and extended Excel rules.
  SmlCellRef get formulaAnchor {
    var col = range.minCol;
    var row = range.minRow;
    if (!isBlankTest && !useCombinedFormulaAnchor) return SmlCellRef(col, row);
    for (final area in additionalRanges) {
      if (area.minCol < col) col = area.minCol;
      if (area.minRow < row) row = area.minRow;
    }
    return SmlCellRef(col, row);
  }

  /// Whether the rule uses Excel's blank or nonblank condition.
  bool get isBlankTest =>
      kind == SmlConditionalKind.containsBlanks ||
      kind == SmlConditionalKind.notContainsBlanks;

  /// Supplies Excel's predicate for newly created blank-cell rules.
  String get blankTestFormula {
    if (formula.isNotEmpty) return formula;
    final comparison = kind == SmlConditionalKind.containsBlanks ? '=0' : '>0';
    return 'LEN(TRIM(${formulaAnchor.a1}))$comparison';
  }

  /// The original XLSX text criterion. A null value denotes a new text rule.
  final String? importedTextCriterion;

  /// Whether this rule matches a text fragment, prefix or suffix.
  bool get isTextTest =>
      kind == SmlConditionalKind.contains ||
      kind == SmlConditionalKind.beginsWith ||
      kind == SmlConditionalKind.endsWith;

  /// Preserves a native predicate, including its absence, until the text changes.
  String get textTestFormula {
    if (importedTextCriterion == formula) return formula2;
    final cell = formulaAnchor.a1;
    String quote(String text) => '"${text.replaceAll('"', '""')}"';
    final needle = quote(formula);
    final searchNeedle = quote(
      formula.replaceAllMapped(RegExp(r'[~*?]'), (match) => '~${match[0]}'),
    );
    return switch (kind) {
      SmlConditionalKind.contains => 'ISNUMBER(SEARCH($searchNeedle,$cell))',
      SmlConditionalKind.beginsWith => 'LEFT($cell,LEN($needle))=$needle',
      SmlConditionalKind.endsWith => 'RIGHT($cell,LEN($needle))=$needle',
      _ => throw StateError('Expected a text rule'),
    };
  }

  /// Whether this rule applies at [ref].
  bool appliesTo(SmlCellRef ref) =>
      range.containsRef(ref) ||
      additionalRanges.any((area) => area.containsRef(ref));

  /// kind API.
  SmlConditionalKind kind;

  /// formula API.
  String formula;

  /// Upper bound for between/notBetween, or the original XLSX text predicate.
  String formula2;

  /// fillRgb API.
  String fillRgb;

  /// fontRgb API.
  String fontRgb;

  /// Rank for top/bottom rules, or the percentage for percent variants.
  int rank;

  /// Threshold/color stops for color scales, data bars, or icon sets.
  final List<SmlColorScaleStop> colorScaleStops;

  /// RGB color for a [SmlConditionalKind.dataBar] rule.
  String dataBarColor;

  /// Excel/ODF icon-set identifier for [SmlConditionalKind.iconSet].
  String iconSetType;

  /// Native rule priority, with lower positive values evaluated first.
  /// Missing or invalid priorities receive an unused positive Int32 value
  /// during XLSX serialization without mutating this model field.
  int? priority;

  /// Whether a matching native rule stops lower-priority rules.
  bool stopIfTrue;

  /// Generated differential-style id, assigned during serialization.
  int? dxfId;

  /// Whether this rule matches [cell] without changing workbook cells/caches.
  /// Supply [workbook] for cross-sheet references and defined names. Unsupported
  /// formulas safely return false; rendering shares a resolver for one pass.
  bool matches(SmlCell cell, SmlWorksheet sheet, {SmlWorkbook? workbook}) =>
      SmlConditionalResolver(
        sheet: sheet,
        workbook: workbook,
      ).matches(this, cell);
}

/// AutoFilter + sort on a worksheet range.
class SmlAutoFilter {
  /// SmlAutoFilter API.
  SmlAutoFilter({required this.range, Map<int, Set<String>>? hiddenValues})
    : hiddenValues = hiddenValues ?? <int, Set<String>>{},
      _importedRange = null;

  /// A filter with native settings stored in the source XLSX worksheet.
  SmlAutoFilter.imported(SmlRange range)
    : range = range,
      hiddenValues = <int, Set<String>>{},
      _importedRange = range;

  final SmlRange? _importedRange;
  final Set<int> _importedFilteredRows = <int>{};
  bool _hasOpaqueImportedCriteria = false;

  /// Records visibility in an XLSX file. Excel saves a single hidden bit for a
  /// row, so the criteria are needed to distinguish filtering from manual hiding.
  /// [allowed] has the visible values of the columns with a list, in small
  /// letters. The file has them as its cells show them, which [shown] tells.
  void recordImportedVisibility(
    Set<int> filteredRows, {
    required bool opaque,
    Map<int, Set<String>> allowed = const {},
    String Function(SmlCell cell)? shown,
  }) {
    _shown = shown;
    _importedFilteredRows.addAll(filteredRows);
    _hasOpaqueImportedCriteria = opaque;
    _importedAllowed.addAll(allowed);
  }

  final _importedAllowed = <int, Set<String>>{};
  String Function(SmlCell cell)? _shown;

  /// What a cell is filtered by, which is '' for a blank one. A number is the
  /// same whether it was typed as 2 or calculated as 2.0.
  static String valueOf(SmlCell? cell) => switch (cell?.value) {
    final double value
        when value.abs() < 1e15 && value == value.truncateToDouble() =>
      '${value.toInt()}',
    final value => value?.toString() ?? '',
  };

  /// Whether [cell] is one of the [allowed] values of a file, in small letters.
  static bool allows(
    Set<String> allowed,
    SmlCell? cell,
    String Function(SmlCell cell)? shown,
  ) =>
      allowed.contains(valueOf(cell).toLowerCase()) ||
      cell != null &&
          (allowed.contains(cell.asString.toLowerCase()) ||
              shown != null &&
                  cell.value != null &&
                  allowed.contains(shown(cell).toLowerCase()));

  /// The texts of a column that the filter does not hide, as [shown] gives
  /// them, without blank ones. Files have these.
  List<String> visibleTexts(
    SmlWorksheet sheet,
    int relativeCol,
    String Function(SmlCell cell) shown,
  ) {
    final hidden = hiddenIn(sheet, relativeCol);
    final texts = <String, Set<String>>{};
    for (final cell in _cells(sheet, relativeCol)) {
      final value = valueOf(cell);
      if (value.isEmpty || hidden.contains(value)) continue;
      final text = shown(cell!);
      if (text.isNotEmpty) (texts[value] ??= {}).add(text);
    }
    return [
      for (final value in texts.keys.toList()..sort(SmlAnalysis.compareValues))
        ...texts[value]!,
    ];
  }

  /// The cells of a column below the header.
  Iterable<SmlCell?> _cells(SmlWorksheet sheet, int relativeCol) sync* {
    for (var row = range.minRow + 1; row <= range.maxRow; row++) {
      yield sheet.cellOrNull(SmlCellRef(range.minCol + relativeCol, row));
    }
  }

  static bool _hides(Set<String> values, SmlCell? cell) =>
      values.contains(valueOf(cell)) || values.contains(cell?.asString ?? '');

  /// This filter for [range] after rows or columns were inserted or deleted.
  /// [row] and [column], the latter relative to the range, give the new place
  /// of one, or null if it is gone.
  SmlAutoFilter moved(
    SmlRange range, {
    required int? Function(int row) row,
    required int? Function(int column) column,
  }) {
    Map<int, Set<String>> lists(Map<int, Set<String>> values) => {
      for (final entry in values.entries) ?column(entry.key): {...entry.value},
    };
    if (!retainsNativeSettings) {
      return SmlAutoFilter(range: range, hiddenValues: lists(hiddenValues));
    }
    return SmlAutoFilter.imported(range)..recordImportedVisibility(
      {for (final index in _importedFilteredRows) ?row(index)},
      opaque: _hasOpaqueImportedCriteria,
      allowed: lists(_importedAllowed),
      shown: _shown,
    );
  }

  /// The values of a column that the filter hides, those of a native filter
  /// included. A blank cell has the value ''.
  Set<String> hiddenIn(SmlWorksheet sheet, int relativeCol) {
    if (!retainsNativeSettings) {
      final values = hiddenValues[relativeCol];
      if (values == null || values.isEmpty) return {};
      return {
        ...values,
        for (final cell in _cells(sheet, relativeCol))
          if (_hides(values, cell)) valueOf(cell),
      };
    }
    final allowed = _importedAllowed[relativeCol];
    if (allowed == null) return {};
    return {
      if (!allowed.contains('')) '',
      for (final cell in _cells(sheet, relativeCol))
        if (!allows(allowed, cell, _shown)) valueOf(cell),
    };
  }

  /// Whether the filter has a list of values for a column.
  bool filters(int relativeCol) => retainsNativeSettings
      ? _importedAllowed.containsKey(relativeCol)
      : hiddenValues[relativeCol]?.isNotEmpty ?? false;

  /// Hides the rows with [values] in a column, and shows its others. The lists
  /// of a native filter become editable, and its other criteria, which nobody
  /// can edit here, end. Rows that it hid are shown if nothing else hides them.
  void hideValues(SmlWorksheet sheet, int relativeCol, Set<String> values) {
    if (retainsNativeSettings) {
      final columns = {
        for (final column in _importedAllowed.keys)
          column: hiddenIn(sheet, column),
      };
      // Tables beside this one can hide the same rows.
      final others = {
        for (final filter in sheet.filters)
          if (!identical(filter, this) && filter.retainsNativeSettings)
            ...filter._importedFilteredRows,
      };
      sheet.hiddenRows.removeAll([
        for (final row
            in _hasOpaqueImportedCriteria
                ? sheet.hiddenRows.where(
                    (row) => row > range.minRow && row <= range.maxRow,
                  )
                : _importedFilteredRows)
          if (!others.contains(row)) row,
      ]);
      hiddenValues.addAll(columns);
    }
    hiddenValues[relativeCol] = {...values};
  }

  /// Whether a row is filtered. Null means native criteria and manual hiding
  /// cannot be distinguished from the saved worksheet state.
  bool? isRowExcludedFromSubtotal(SmlWorksheet sheet, int row) {
    if (!retainsNativeSettings) return isRowHidden(sheet, row);
    if (_importedFilteredRows.contains(row)) return true;
    if (_hasOpaqueImportedCriteria &&
        row > range.minRow &&
        row <= range.maxRow &&
        sheet.isRowHidden(row)) {
      return null;
    }
    return false;
  }

  /// Use the native filter until the range or criteria are edited.
  bool get retainsNativeSettings =>
      identical(range, _importedRange) && hiddenValues.isEmpty;

  /// range API.
  SmlRange range;

  /// Column index (relative to [range.minCol]) → values hidden by the filter.
  final Map<int, Set<String>> hiddenValues;

  /// enabled API.
  bool get enabled => hiddenValues.values.any((Set<String> v) => v.isNotEmpty);

  /// isRowHidden API.
  bool isRowHidden(SmlWorksheet sheet, int row) {
    if (row < range.minRow || row > range.maxRow) {
      return false;
    }
    if (row == range.minRow) {
      return false;
    }
    for (final MapEntry<int, Set<String>> entry in hiddenValues.entries) {
      if (entry.value.isEmpty) {
        continue;
      }
      final int col = range.minCol + entry.key;
      if (_hides(entry.value, sheet.cellOrNull(SmlCellRef(col, row)))) {
        return true;
      }
    }
    return false;
  }

  /// The values of a column below the header, numbers first and texts in the
  /// order of a dictionary, without blank ones.
  List<String> uniqueValues(SmlWorksheet sheet, int relativeCol) {
    final values = {
      for (final cell in _cells(sheet, relativeCol)) valueOf(cell),
    }..remove('');
    return values.toList()..sort(SmlAnalysis.compareValues);
  }
}

/// Sort one column inside a range.
class SmlSortKey {
  /// SmlSortKey API.
  const SmlSortKey({required this.column, this.ascending = true});

  /// Absolute column index.
  final int column;

  /// ascending API.
  final bool ascending;
}

/// Sort / filter / validate / paint helpers.
abstract final class SmlAnalysis {
  /// Numbers come before texts, and texts are in the order of a dictionary.
  static int compareValues(String left, String right) =>
      switch ((double.tryParse(left), double.tryParse(right))) {
        (final double ln, final double rn) => ln.compareTo(rn),
        (double(), null) => -1,
        (null, double()) => 1,
        _ => compareOfficeText(left, right),
      };

  /// sort API.
  /// The first row of [range] is a header that stays in place unless
  /// [hasHeader] is false.
  static void sort(
    SmlWorksheet sheet,
    SmlRange range,
    List<SmlSortKey> keys, {
    bool hasHeader = true,
  }) {
    if (keys.isEmpty) {
      return;
    }
    final int header = hasHeader ? range.minRow : range.minRow - 1;
    final List<int> body = <int>[
      for (int r = header + 1; r <= range.maxRow; r++) r,
    ];
    body.sort((int a, int b) {
      for (final SmlSortKey key in keys) {
        final String left = sheet.cell(SmlCellRef(key.column, a)).asString;
        final String right = sheet.cell(SmlCellRef(key.column, b)).asString;
        // Blank cells are last in either direction.
        if (left.isEmpty || right.isEmpty) {
          if (left.isEmpty && right.isEmpty) continue;
          return left.isEmpty ? 1 : -1;
        }
        final int cmp = compareValues(left, right);
        if (cmp != 0) {
          return key.ascending ? cmp : -cmp;
        }
      }
      // Equal rows keep their order, which List.sort alone does not ensure.
      return a.compareTo(b);
    });
    _placeRows(sheet, range, body, header + 1);
  }

  /// Writes the [rows] of [range] one below the other, from the row [first] on.
  /// Relative references of a formula move with it, as in Excel.
  static void _placeRows(
    SmlWorksheet sheet,
    SmlRange range,
    List<int> rows,
    int first,
  ) {
    final List<Map<int, SmlCell>> snapshot = <Map<int, SmlCell>>[
      for (final int r in rows)
        <int, SmlCell>{
          for (int c = range.minCol; c <= range.maxCol; c++)
            c: sheet.cell(SmlCellRef(c, r)).copy(),
        },
    ];
    for (int i = 0; i < rows.length; i++) {
      final int dest = first + i;
      if (rows[i] == dest) continue;
      for (int c = range.minCol; c <= range.maxCol; c++) {
        final SmlCell src = snapshot[i][c]!;
        final SmlCell cell = sheet.cell(SmlCellRef(c, dest));
        cell.assign(src);
        if (src.formula case final formula?) {
          cell.formula = FormulaRefShift.shift(formula, rows: dest - rows[i]);
        }
      }
    }
  }

  /// applyConditional API.
  static void applyConditional(SmlWorksheet sheet) {
    for (final SmlConditionalRule rule in sheet.conditionalFormats) {
      if (rule.kind == SmlConditionalKind.colorScale) {
        _applyColorScale(sheet, rule);
        continue;
      }
      // Disjoint targets can cover entire columns. The display resolver
      // evaluates implicit cells lazily without storing them in the grid.
      final cells = rule.additionalRanges.isEmpty
          ? rule.range.cells.map(sheet.cell)
          : sheet.allCells.where((cell) => rule.appliesTo(cell.ref));
      final resolver = SmlConditionalResolver(sheet: sheet);
      for (final cell in cells) {
        if (resolver.matches(rule, cell)) {
          if (rule.fillRgb.isNotEmpty) {
            cell.fillRgb = rule.fillRgb;
          }
          if (rule.fontRgb.isNotEmpty) {
            cell.fontRgb = rule.fontRgb;
          }
        }
      }
    }
  }

  static void _applyColorScale(SmlWorksheet sheet, SmlConditionalRule rule) {
    final stops = rule.colorScaleStops;
    if (stops.length < 2) return;
    final cells = sheet.allCells.where((cell) => rule.appliesTo(cell.ref));
    final values = <double>[for (final cell in cells) ?cell.asNumber];
    if (values.isEmpty) return;
    final sorted = [...values]..sort();
    final resolved = [for (final stop in stops) stop.resolveThreshold(sorted)];
    if (resolved.any((value) => value == null)) return;
    final thresholds = [for (final value in resolved) value!];
    for (final cell in cells) {
      final value = cell.asNumber;
      if (value == null) continue;
      var index = 0;
      while (index + 1 < thresholds.length && value > thresholds[index + 1]) {
        index++;
      }
      index = index.clamp(0, thresholds.length - 2);
      final left = thresholds[index];
      final right = thresholds[index + 1];
      final t = right == left ? 0.0 : (value - left) / (right - left);
      cell.fillRgb = _interpolateColor(
        stops[index].colorRgb,
        stops[index + 1].colorRgb,
        t.clamp(0, 1),
      );
    }
  }

  static String _interpolateColor(String from, String to, double t) {
    int channel(String value, int index) =>
        int.parse(value.substring(index * 2, index * 2 + 2), radix: 16);
    final a = [for (var i = 0; i < 3; i++) channel(from, i)];
    final b = [for (var i = 0; i < 3; i++) channel(to, i)];
    return [
      for (var i = 0; i < 3; i++)
        (a[i] + (b[i] - a[i]) * t)
            .round()
            .clamp(0, 255)
            .toRadixString(16)
            .padLeft(2, '0'),
    ].join().toUpperCase();
  }

  /// The block of cells with content around [at], as Excel takes it for a table
  /// when a single cell is selected.
  static SmlRange region(SmlWorksheet sheet, SmlCellRef at) {
    var (c0, c1, r0, r1) = (at.col, at.col, at.row, at.row);
    bool filled(int col, int row) =>
        col >= 0 &&
        row >= 0 &&
        (sheet.cellOrNull(SmlCellRef(col, row))?.hasContent ?? false);
    bool inRow(int row) {
      for (var c = c0 - 1; c <= c1 + 1; c++) {
        if (filled(c, row)) return true;
      }
      return false;
    }

    bool inColumn(int col) {
      for (var r = r0 - 1; r <= r1 + 1; r++) {
        if (filled(col, r)) return true;
      }
      return false;
    }

    for (var grown = true; grown;) {
      grown = false;
      for (; inRow(r1 + 1); grown = true) {
        r1++;
      }
      for (; inRow(r0 - 1); grown = true) {
        r0--;
      }
      for (; inColumn(c1 + 1); grown = true) {
        c1++;
      }
      for (; inColumn(c0 - 1); grown = true) {
        c0--;
      }
    }
    return SmlRange(SmlCellRef(c0, r0), SmlCellRef(c1, r1));
  }

  /// The rows of [range] that repeat an earlier one, below its header. The
  /// case of letters does not count, as in Excel, and blank rows are none.
  static List<int> duplicateRows(SmlWorksheet sheet, SmlRange range) {
    final seen = <String>{};
    final rows = <int>[];
    for (int r = range.minRow + 1; r <= range.maxRow; r++) {
      final values = <String>[
        for (int c = range.minCol; c <= range.maxCol; c++)
          sheet.cellOrNull(SmlCellRef(c, r))?.asString ?? '',
      ];
      if (values.every((value) => value.isEmpty)) continue;
      if (!seen.add(values.join('\u0001').toLowerCase())) rows.add(r);
    }
    return rows;
  }

  /// Removes the [duplicateRows] of [range], and moves the rows below them up.
  /// Returns how many there were.
  static int removeDuplicates(SmlWorksheet sheet, SmlRange range) {
    final duplicates = duplicateRows(sheet, range).toSet();
    if (duplicates.isEmpty) return 0;
    _placeRows(sheet, range, [
      for (int r = range.minRow + 1; r <= range.maxRow; r++)
        if (!duplicates.contains(r)) r,
    ], range.minRow + 1);
    for (int r = range.maxRow - duplicates.length + 1; r <= range.maxRow; r++) {
      for (int c = range.minCol; c <= range.maxCol; c++) {
        sheet.cellOrNull(SmlCellRef(c, r))
          ?..value = null
          ..formula = null;
      }
    }
    return duplicates.length;
  }

  /// Returns an error string when [text] violates a rule covering [ref].
  static String? validateInput(
    SmlWorksheet sheet,
    SmlCellRef ref,
    String text,
  ) {
    for (final SmlDataValidation rule in sheet.activeValidations) {
      if (rule.range.containsRef(ref) && !rule.accepts(text)) {
        return rule.error.isEmpty
            ? 'This value does not match the data validation restrictions.'
            : rule.error;
      }
    }
    return null;
  }

  /// Fills empty cells in [range] from the first populated cell in each column.
  static void fillSeries(SmlWorksheet sheet, SmlRange range) {
    for (int c = range.minCol; c <= range.maxCol; c++) {
      SmlCell? seed;
      var seedRow = range.minRow;
      SmlCell? second;
      var secondRow = range.minRow;
      for (int r = range.minRow; r <= range.maxRow; r++) {
        final SmlCell cell = sheet.cell(SmlCellRef(c, r));
        if (!cell.hasContent) {
          continue;
        }
        if (seed == null) {
          seed = cell;
          seedRow = r;
        } else {
          second = cell;
          secondRow = r;
          break;
        }
      }
      if (seed == null) {
        continue;
      }
      final double? a = seed.asNumber;
      final double? b = second?.asNumber;
      final double step;
      if (a != null && b != null && secondRow != seedRow) {
        step = (b - a) / (secondRow - seedRow);
      } else if (a != null) {
        step = 1;
      } else {
        step = 0;
      }
      for (int r = seedRow + 1; r <= range.maxRow; r++) {
        final SmlCell cell = sheet.cell(SmlCellRef(c, r));
        if (cell.hasContent) {
          continue;
        }
        if (a != null) {
          cell
            ..type = SmlCellType.number
            ..formula = null
            ..value = a + step * (r - seedRow);
        } else {
          cell
            ..type = seed.type
            ..formula = null
            ..value = seed.value;
        }
      }
    }
  }
}

/// A cell comment (`comments.xml`).
class SmlComment {
  /// SmlComment API.
  SmlComment({
    required this.ref,
    required this.text,
    this.author = 'CrispOffice',
  });

  /// ref API.
  SmlCellRef ref;

  /// text API.
  String text;

  /// author API.
  String author;
}

/// Worksheet protection flag.
class SmlSheetProtection {
  /// SmlSheetProtection API.
  SmlSheetProtection({
    this.enabled = true,
    this.allowSelectLocked = true,
    this.password = '',
    this.nativeAttributes = const {},
  });

  /// enabled API.
  bool enabled;

  /// allowSelectLocked API.
  bool allowSelectLocked;

  /// Protection that only [password] takes off, also after saving. Salted and
  /// hashed as Excel does it, which takes a moment on purpose.
  factory SmlSheetProtection.withPassword(String password) {
    if (password.isEmpty) return SmlSheetProtection();
    final random = math.Random.secure();
    final salt = [for (var i = 0; i < 16; i++) random.nextInt(256)];
    const rounds = 100000;
    return SmlSheetProtection(
      nativeAttributes: {
        'algorithmName': 'SHA-512',
        'hashValue': base64.encode(_hash(sha512, salt, password, rounds)),
        'saltValue': base64.encode(salt),
        'spinCount': '$rounds',
        'sheet': '1',
      },
    );
  }

  static List<int> _hash(
    Hash algorithm,
    List<int> salt,
    String password,
    int rounds,
  ) {
    var hash = algorithm.convert([
      ...salt,
      for (final unit in password.codeUnits) ...[unit & 0xFF, unit >> 8],
    ]).bytes;
    final block = Uint8List(hash.length + 4);
    final counter = ByteData.sublistView(block, hash.length);
    for (var i = 0; i < rounds; i++) {
      block.setAll(0, hash);
      counter.setUint32(0, i, Endian.little);
      hash = algorithm.convert(block).bytes;
    }
    return hash;
  }

  /// Whether a password is needed to take the protection off.
  bool get needsPassword =>
      enabled &&
      (password.isNotEmpty ||
          (nativeAttributes['hashValue']?.isNotEmpty ?? false) ||
          (nativeAttributes['password']?.isNotEmpty ?? false));

  /// Whether [text] is the password. Null if the file protects it in a way that
  /// cannot be checked here.
  bool? isPassword(String text) {
    if (!needsPassword) return true;
    if (password.isNotEmpty) return text == password;
    final hash = nativeAttributes['hashValue'] ?? '';
    if (hash.isNotEmpty) {
      final algorithm = switch (nativeAttributes['algorithmName']
          ?.toUpperCase()) {
        'SHA-512' => sha512,
        'SHA-384' => sha384,
        'SHA-256' => sha256,
        'SHA-1' => sha1,
        'MD5' => md5,
        _ => null,
      };
      final rounds = int.tryParse(nativeAttributes['spinCount'] ?? '0');
      // The format allows ten million, which is already a long wait.
      if (algorithm == null ||
          rounds == null ||
          rounds < 0 ||
          rounds > 10000000) {
        return null;
      }
      try {
        final salt = base64.decode(nativeAttributes['saltValue'] ?? '');
        return base64.encode(_hash(algorithm, salt, text, rounds)) ==
            base64.encode(base64.decode(hash));
      } on FormatException {
        return null;
      }
    }
    // Before Excel 2013: 15 bits that many passwords share.
    final expected = int.tryParse(nativeAttributes['password']!, radix: 16);
    if (expected == null) return null;
    var value = 0;
    for (final unit in text.codeUnits.reversed) {
      value = (value >> 14 & 1 | value << 1 & 0x7FFF) ^ unit & 0xFFFF;
    }
    value = (value >> 14 & 1 | value << 1 & 0x7FFF) ^ text.length ^ 0xCE4B;
    return value == expected;
  }

  /// Optional plaintext password checked by the host before unprotecting.
  String password;

  /// What the file says about its protection: the hash of the password and
  /// what is allowed all the same.
  final Map<String, String> nativeAttributes;

  /// Whether pictures, charts and comments are protected, too.
  bool get protectsObjects =>
      enabled && const {'1', 'true'}.contains(nativeAttributes['objects']);

  /// Whether the file allows [action], such as `insertRows`, `deleteColumns`
  /// or `formatRows`, although the sheet is protected.
  bool allows(String action) =>
      !enabled || const {'0', 'false'}.contains(nativeAttributes[action]);
}
