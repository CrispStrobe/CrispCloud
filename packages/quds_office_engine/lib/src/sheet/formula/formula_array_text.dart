part of 'formula_functions.dart';

const _invalidArrayArgument = FormulaErrorValue('#VALUE!');
const _emptyArray = FormulaErrorValue('#CALC!');
const _noMatch = FormulaErrorValue('#N/A');

Object? _arrayArgument(List<FormulaNode> args, int index, FormulaContext ctx) =>
    index < args.length ? evaluateArrayOperand(args[index], ctx) : null;

List<List<Object?>> _arrayRows(Object? value) => switch (value) {
  FormulaSpill(:final rows) => rows,
  List<Object?>() => [value],
  _ => [
    [value],
  ],
};

List<List<Object?>> _transposeRows(List<List<Object?>> rows) => [
  for (var c = 0; c < rows.first.length; c++) [for (final row in rows) row[c]],
];

FormulaSpill _spillValues(List<List<Object?>> rows) => FormulaSpill([
  for (final row in rows) [for (final value in row) value ?? 0],
]);

Object? _catchFormulaErrors(
  List<FormulaNode> args,
  FormulaContext ctx, {
  required bool onlyNa,
}) {
  var value = args.firstOrNull?.eval(ctx);
  // An unsupported expression must retain its authored Excel cache.
  final unsupported = FormulaErrorValue.unsupportedIn(value);
  if (unsupported != null) return unsupported;
  if (onlyNa && value is FormulaSpill) {
    if (ctx.legacyScalarIfNa) {
      value = value.rows.firstOrNull?.firstOrNull;
    } else {
      ctx.evaluatedArrayIfNa = true;
    }
  }

  bool catches(Object? value) =>
      value is FormulaErrorValue && (!onlyNa || value.code == '#N/A');
  if (value is! FormulaSpill) {
    return catches(value) ? (args.length > 1 ? args[1].eval(ctx) : 0) : value;
  }
  if (!value.rows.any((row) => row.any(catches))) return value;

  final replacement = args.length > 1 ? evaluateArrayOperand(args[1], ctx) : 0;
  final unsupportedReplacement = FormulaErrorValue.unsupportedIn(replacement);
  if (unsupportedReplacement != null) return unsupportedReplacement;
  final replacementRows = _arrayRows(replacement);
  final replacementWidth = replacementRows.firstOrNull?.length ?? 0;
  Object? replacementAt(int row, int col) {
    final r = replacementRows.length == 1 ? 0 : row;
    final c = replacementWidth == 1 ? 0 : col;
    return r < replacementRows.length && c < replacementRows[r].length
        ? replacementRows[r][c]
        : _noMatch;
  }

  ctx.budget?.spendRange(value.rows.length * value.rows.first.length);
  return FormulaSpill([
    for (final (r, row) in value.rows.indexed)
      [
        for (final (c, item) in row.indexed)
          catches(item) ? replacementAt(r, c) : item,
      ],
  ]);
}

Object? _anchorArray(List<FormulaNode> args, FormulaContext ctx) {
  if (args.length != 1 || args.single is! CellNode) {
    return _invalidArrayArgument;
  }
  final anchor = args.single as CellNode;
  final sheet = anchor.sheetName == null
      ? ctx.sheet
      : ctx.workbook.sheetByName(anchor.sheetName!);
  if (sheet == null) return const FormulaErrorValue('#REF!');
  final resolve = ctx.resolveSpill;
  if (resolve != null) return resolve(sheet, anchor.ref);
  final range = sheet.cellOrNull(anchor.ref)?.currentSpillRange;
  if (range == null) return const FormulaErrorValue('#REF!');
  return RangeNode(range, sheetName: anchor.sheetName).evalArray(ctx);
}

Object? _filterArray(List<FormulaNode> args, FormulaContext ctx) {
  if (args.length < 2 || args.length > 3) return _invalidArrayArgument;
  final source = _arrayArgument(args, 0, ctx);
  final mask = _arrayArgument(args, 1, ctx);
  final unsupported =
      FormulaErrorValue.unsupportedIn(source) ??
      FormulaErrorValue.unsupportedIn(mask);
  if (unsupported != null) return unsupported;
  if (source is FormulaErrorValue) return source;
  if (mask is FormulaErrorValue) return mask;

  final rows = _arrayRows(source);
  final maskRows = _arrayRows(mask);
  if (rows.isEmpty || rows.first.isEmpty) return _emptyArray;
  if (maskRows.isEmpty || maskRows.first.isEmpty) return _invalidArrayArgument;
  final bool byColumn =
      maskRows.length == 1 && maskRows.first.length == rows.first.length;
  final bool byRow =
      maskRows.first.length == 1 && maskRows.length == rows.length;
  if (!byRow && !byColumn) return _invalidArrayArgument;
  final candidates = byRow ? rows : _transposeRows(rows);
  final flags = byRow ? maskRows.map((row) => row.single) : maskRows.single;
  final selected = <List<Object?>>[];
  for (final (index, flag) in flags.indexed) {
    if (flag is FormulaErrorValue) return flag;
    final include = FormulaFunctions._logicalScalar(flag);
    if (include == null) return _invalidArrayArgument;
    if (include) selected.add(candidates[index]);
  }
  if (selected.isEmpty) {
    return _arrayArgument(args, 2, ctx) ?? _emptyArray;
  }
  return _spillValues(byRow ? selected : _transposeRows(selected));
}

Object? _sortArray(List<FormulaNode> args, FormulaContext ctx) {
  if (args.isEmpty || args.length > 4) return _invalidArrayArgument;
  final source = _arrayArgument(args, 0, ctx);
  final index = _arrayArgument(args, 1, ctx) ?? 1;
  final order = _arrayArgument(args, 2, ctx) ?? 1;
  final byColumn = _arrayArgument(args, 3, ctx);
  final error = _arrayFunctionError(source, [index, order, byColumn]);
  if (error != null) return error;
  final rows = _arrayRows(source);
  if (rows.isEmpty || rows.first.isEmpty) return _emptyArray;

  final sortIndex = _arrayInteger(index);
  final direction = _arrayInteger(order);
  final columns = FormulaFunctions._logicalScalar(byColumn);
  if (sortIndex == null ||
      sortIndex < 1 ||
      columns == null ||
      sortIndex > (columns ? rows.length : rows.first.length) ||
      (direction != 1 && direction != -1)) {
    return _invalidArrayArgument;
  }
  final candidates = columns ? _transposeRows(rows) : rows;
  final keys = candidates.indexed.toList();
  keys.sort((a, b) {
    final first = a.$2[sortIndex - 1];
    final second = b.$2[sortIndex - 1];
    final cmp = _sortArrayValue(first, second, direction!);
    return cmp == 0 ? a.$1.compareTo(b.$1) : cmp;
  });
  final ordered = [for (final item in keys) item.$2];
  return _spillValues(columns ? _transposeRows(ordered) : ordered);
}

int _sortArrayValue(Object? a, Object? b, int direction) {
  if (a == null || b == null) {
    if (a == b) return 0;
    return a == null ? 1 : -1;
  }
  int typeOrder(Object value) => switch (value) {
    num() => 0,
    String() => 1,
    bool() => 2,
    FormulaErrorValue() => 3,
    _ => 4,
  };
  final type = typeOrder(a).compareTo(typeOrder(b));
  if (type != 0) return type * direction;
  final value = switch ((a, b)) {
    (final num a, final num b) => a == b ? 0 : a.compareTo(b),
    (final String a, final String b) => a.toLowerCase().compareTo(
      b.toLowerCase(),
    ),
    (final bool a, final bool b) => a == b ? 0 : (a ? 1 : -1),
    _ => 0,
  };
  return value * direction;
}

Object? _uniqueArray(List<FormulaNode> args, FormulaContext ctx) {
  if (args.isEmpty || args.length > 3) return _invalidArrayArgument;
  final source = _arrayArgument(args, 0, ctx);
  final byColumn = _arrayArgument(args, 1, ctx);
  final exactlyOnce = _arrayArgument(args, 2, ctx);
  final error = _arrayFunctionError(source, [byColumn, exactlyOnce]);
  if (error != null) return error;
  final rows = _arrayRows(source);
  if (rows.isEmpty || rows.first.isEmpty) return _emptyArray;
  final columns = FormulaFunctions._logicalScalar(byColumn);
  final once = FormulaFunctions._logicalScalar(exactlyOnce);
  if (columns == null || once == null) return _invalidArrayArgument;

  final candidates = columns ? _transposeRows(rows) : rows;
  final counts = <String, (List<Object?>, int)>{};
  for (final row in candidates) {
    final key = _uniqueRowKey(row);
    final old = counts[key];
    counts[key] = old == null ? (row, 1) : (old.$1, old.$2 + 1);
  }
  final distinct = [
    for (final (row, count) in counts.values)
      if (!once || count == 1) row,
  ];
  if (distinct.isEmpty) return _emptyArray;
  return _spillValues(columns ? _transposeRows(distinct) : distinct);
}

String _uniqueRowKey(List<Object?> row) {
  final key = StringBuffer();
  for (final value in row) {
    final (type, text) = switch (value) {
      String() => ('s', value.toLowerCase()),
      num() => ('n', formulaString(value)),
      bool() => ('b', formulaString(value)),
      FormulaErrorValue(:final code) => ('e', code),
      null => ('z', ''),
      _ => ('o', formulaString(value)),
    };
    key.write('$type${text.length}:$text');
  }
  return key.toString();
}

FormulaErrorValue? _arrayFunctionError(Object? source, List<Object?> options) {
  final unsupported =
      FormulaErrorValue.unsupportedIn(source) ??
      FormulaErrorValue.unsupportedIn(options);
  return unsupported ??
      (source is FormulaErrorValue
          ? source
          : options.whereType<FormulaErrorValue>().firstOrNull);
}

int? _arrayInteger(Object? value) {
  if (value is List || value is FormulaSpill) return null;
  final number = asFormulaNumber(value);
  return number != null && number.isFinite ? number.toInt() : null;
}

Object? _textAtDelimiter(
  List<FormulaNode> args,
  FormulaContext ctx, {
  required bool after,
}) {
  if (args.length < 2 || args.length > 6) return _invalidArrayArgument;
  final source = _arrayArgument(args, 0, ctx);
  final delimiter = _arrayArgument(args, 1, ctx);
  final instance = _arrayArgument(args, 2, ctx) ?? 1;
  final matchMode = _arrayArgument(args, 3, ctx) ?? 0;
  final matchEnd = _arrayArgument(args, 4, ctx) ?? 0;
  final options = [delimiter, instance, matchMode, matchEnd];
  final error = _arrayFunctionError(source, options);
  if (error != null) return error;
  if ([
    source,
    ...options,
  ].any((value) => value is FormulaSpill || value is List)) {
    return _invalidArrayArgument;
  }
  final text = formulaString(source);
  final separator = formulaString(delimiter);
  final nth = _arrayInteger(instance);
  final mode = _arrayInteger(matchMode);
  final edge = _arrayInteger(matchEnd);
  if (nth == null ||
      nth == 0 ||
      (mode != 0 && mode != 1) ||
      (edge != 0 && edge != 1)) {
    return _invalidArrayArgument;
  }
  if (text.isEmpty) return '';
  if (nth > text.length || nth < -text.length) return _invalidArrayArgument;
  if (separator.isEmpty) return after == (nth > 0) ? text : '';

  final escaped = RegExp.escape(separator);
  final pattern = RegExp(
    nth > 0 ? escaped : '(?=$escaped)',
    caseSensitive: mode == 0,
    unicode: true,
  );
  ctx.budget?.spendText(text.length);
  var remaining = nth.abs();
  if (nth > 0) {
    for (final match in pattern.allMatches(text)) {
      if (--remaining == 0) {
        return after
            ? text.substring(match.end)
            : text.substring(0, match.start);
      }
    }
  } else {
    final indexes = pattern
        .allMatches(text)
        .map((match) => match.start)
        .toList();
    var boundary = text.length;
    for (final start in indexes.reversed) {
      final end = start + separator.length;
      if (end > boundary) continue;
      if (--remaining == 0) {
        return after ? text.substring(end) : text.substring(0, start);
      }
      boundary = start;
    }
  }
  if (edge == 1 && remaining == 1) return after == (nth > 0) ? '' : text;
  return _arrayArgument(args, 5, ctx) ?? _noMatch;
}

Object? _splitText(List<FormulaNode> args, FormulaContext ctx) {
  if (args.length < 2 || args.length > 6) return _invalidArrayArgument;
  final source = _arrayArgument(args, 0, ctx);
  final cols = _arrayArgument(args, 1, ctx);
  final rows = _arrayArgument(args, 2, ctx);
  final ignoreEmpty = _arrayArgument(args, 3, ctx);
  final matchMode = _arrayArgument(args, 4, ctx) ?? 0;
  final pad = _arrayArgument(args, 5, ctx) ?? _noMatch;
  final error =
      _arrayFunctionError(source, [cols, rows, ignoreEmpty, matchMode]) ??
      FormulaErrorValue.unsupportedIn(pad);
  if (error != null) return error;
  if (source is FormulaSpill ||
      source is List ||
      pad is FormulaSpill ||
      pad is List) {
    return _invalidArrayArgument;
  }
  final ignore = FormulaFunctions._logicalScalar(ignoreEmpty);
  final mode = _arrayInteger(matchMode);
  if (ignore == null || (mode != 0 && mode != 1)) return _invalidArrayArgument;

  List<Object?> delimiters(Object? value) =>
      value == null ? const [] : [for (final row in _arrayRows(value)) ...row];
  final columnSeparators = delimiters(cols);
  final rowSeparators = delimiters(rows);
  final separators = [...columnSeparators, ...rowSeparators];
  if (separators.isEmpty) return _invalidArrayArgument;
  final delimiterError = separators.whereType<FormulaErrorValue>().firstOrNull;
  if (delimiterError != null) return delimiterError;
  if (separators.any((value) => formulaString(value).isEmpty)) {
    return _invalidArrayArgument;
  }
  RegExp? compile(List<Object?> values) => values.isEmpty
      ? null
      : RegExp(
          values.map((value) => RegExp.escape(formulaString(value))).join('|'),
          caseSensitive: mode == 0,
          unicode: true,
        );
  final rowPattern = compile(rowSeparators);
  final columnPattern = compile(columnSeparators);

  final text = formulaString(source);
  ctx.budget?.spendText(text.length);
  final rowTexts = rowPattern == null ? [text] : text.split(rowPattern);
  final output = <List<Object?>>[];
  var width = 0;
  for (final rowText in rowTexts) {
    final fields = columnPattern == null
        ? [rowText]
        : rowText.split(columnPattern);
    if (ignore) fields.removeWhere((value) => value.isEmpty);
    if (fields.isEmpty) continue;
    width = math.max(width, fields.length);
    output.add(fields);
  }
  if (output.isEmpty) return _emptyArray;
  ctx.budget?.spendRange(output.length * width);
  return FormulaSpill([
    for (final row in output)
      [for (var c = 0; c < width; c++) c < row.length ? row[c] : pad],
  ]);
}
