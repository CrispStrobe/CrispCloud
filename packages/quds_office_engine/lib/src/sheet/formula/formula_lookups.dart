part of 'formula_functions.dart';

/// Lazily reads worksheet ranges so exact lookups can stop at the first match
/// and binary searches don't allocate whole rows or columns.
final class _LookupGrid {
  const _LookupGrid(this.height, this.width, this.read, {this.reference});

  final int height;
  final int width;
  final Object? Function(int row, int col) read;
  final ({SmlRange range, SmlWorksheet sheet, FormulaContext context})?
  reference;

  bool get isVector => height == 1 || width == 1;
  int get length => height == 1 ? width : height;

  Object? at(int index) => height == 1 ? read(0, index) : read(index, 0);

  Iterable<int> linePositions({
    required bool horizontal,
    required bool reverse,
    required bool skipEmpty,
  }) sync* {
    final length = horizontal ? width : height;
    final source = reference;
    final sparse = skipEmpty && source != null && length >= 16384;
    // Keep an early match cheap in common dense key columns. If it is farther
    // away, walk the remaining stored keys without expanding an entire axis.
    final initial = sparse ? 128 : length;
    for (var i = 0; i < initial; i++) {
      yield reverse ? length - 1 - i : i;
    }
    if (!sparse) return;
    final range = source.range;
    final tail = reverse ? 0 : initial;
    final last = reverse ? length - initial - 1 : length - 1;
    final keys = SmlRange(
      SmlCellRef(
        range.minCol + (horizontal ? tail : 0),
        range.minRow + (horizontal ? 0 : tail),
      ),
      SmlCellRef(
        range.minCol + (horizontal ? last : 0),
        range.minRow + (horizontal ? 0 : last),
      ),
    );
    final stored = source.context.storedCellsInRowOrder(source.sheet, keys);
    for (final cell in reverse ? stored.reversed : stored) {
      yield horizontal ? cell.col - range.minCol : cell.row - range.minRow;
    }
  }

  static Object resolve(FormulaNode node, FormulaContext ctx) {
    final isBinding =
        node is NamedRangeNode &&
        node.sheetName == null &&
        ctx.lets.containsKey(node.name.toUpperCase());
    final reference =
        node is CallNode || isBinding || FormulaFunctions._isExternal(node, ctx)
        ? null
        : FormulaFunctions._conditionalRange(ctx, node);
    if (reference is FormulaErrorValue) return reference;
    if (reference is ({SmlRange range, SmlWorksheet sheet})) {
      final range = reference.range;
      return _LookupGrid(
        range.maxRow - range.minRow + 1,
        range.maxCol - range.minCol + 1,
        (row, col) {
          ctx.budget?.spendRange(1);
          return ctx.valueOf(
            SmlCellRef(range.minCol + col, range.minRow + row),
            onSheet: reference.sheet,
          );
        },
        reference: (range: range, sheet: reference.sheet, context: ctx),
      );
    }
    final value = evaluateArrayOperand(node, ctx);
    if (value is FormulaErrorValue) return value;
    if (value is FormulaSpill) {
      final width = value.rows.firstOrNull?.length ?? 0;
      if (width == 0 || value.rows.any((row) => row.length != width)) {
        return _FormulaLookups.invalid;
      }
      return _LookupGrid(
        value.rows.length,
        width,
        (row, col) => value.rows[row][col],
      );
    }
    if (value is List<Object?>) {
      if (value.isEmpty) return _FormulaLookups.invalid;
      return _LookupGrid(value.length, 1, (row, _) => value[row]);
    }
    return _LookupGrid(1, 1, (_, _) => value);
  }

  Object? output(FormulaContext ctx, int row, int col, int rows, int cols) {
    if (rows == 1 && cols == 1) return read(row, col) ?? 0;
    ctx.budget?.spendRange(rows * cols);
    return FormulaSpill([
      for (var r = row; r < row + rows; r++)
        [for (var c = col; c < col + cols; c++) read(r, c) ?? 0],
    ]);
  }
}

abstract final class _FormulaLookups {
  static const functions = {
    'INDEX',
    'MATCH',
    'XMATCH',
    'XLOOKUP',
    'VLOOKUP',
    'HLOOKUP',
    'LOOKUP',
  };

  static const invalid = FormulaErrorValue('#VALUE!');
  static const missing = FormulaErrorValue('#N/A');
  static const referenceError = FormulaErrorValue('#REF!');

  static Object? call(
    String name,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) => switch (name) {
    'INDEX' => _index(args, ctx),
    'VLOOKUP' || 'HLOOKUP' => _table(args, ctx, horizontal: name == 'HLOOKUP'),
    'LOOKUP' => _lookup(args, ctx),
    _ => _matchOrXLookup(name, args, ctx),
  };

  static int? _integer(Object? value, {required int whenEmpty}) {
    if (value == null) return whenEmpty;
    final number = asFormulaNumber(value);
    return number != null && number.isFinite ? number.truncate() : null;
  }

  static Object? _index(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length < 2 || args.length > 4) return invalid;
    final grid = _LookupGrid.resolve(args[0], ctx);
    if (grid is! _LookupGrid) return grid;
    final rowValue = args[1].eval(ctx);
    final colValue = args.length >= 3 ? args[2].eval(ctx) : null;
    final areaValue = args.length == 4 ? args[3].eval(ctx) : null;
    for (final value in [rowValue, colValue, areaValue]) {
      if (value is FormulaErrorValue) return value;
    }
    final area = _integer(areaValue, whenEmpty: 1);
    var row = _integer(rowValue, whenEmpty: 0);
    var col = _integer(colValue, whenEmpty: 0);
    if (row == null || col == null || area == null) return invalid;
    if (area != 1) return referenceError;
    if (args.length == 2 && grid.height == 1) {
      col = row;
      row = 1;
    } else if (args.length == 2) {
      if (grid.width != 1) return referenceError;
      col = 1;
    }
    if (row < 0 || col < 0 || row > grid.height || col > grid.width) {
      return referenceError;
    }
    return grid.output(
      ctx,
      row == 0 ? 0 : row - 1,
      col == 0 ? 0 : col - 1,
      row == 0 ? grid.height : 1,
      col == 0 ? grid.width : 1,
    );
  }

  static Object? _table(
    List<FormulaNode> args,
    FormulaContext ctx, {
    required bool horizontal,
  }) {
    if (args.length < 3 || args.length > 4) return invalid;
    final key = args[0].eval(ctx) ?? 0;
    if (key is FormulaErrorValue) return key;
    final grid = _LookupGrid.resolve(args[1], ctx);
    if (grid is! _LookupGrid) return grid;
    final indexValue = args[2].eval(ctx);
    final approxValue = args.length == 4 ? args[3].eval(ctx) : true;
    if (indexValue is FormulaErrorValue) return indexValue;
    if (approxValue is FormulaErrorValue) return approxValue;
    final index = _integer(indexValue, whenEmpty: 0);
    final approximate = FormulaFunctions._logicalScalar(approxValue);
    if (index == null || index < 1 || approximate == null) return invalid;
    if (index > (horizontal ? grid.height : grid.width)) return referenceError;
    final found = _linear(
      key,
      grid,
      horizontal: horizontal,
      match: approximate ? -1 : 2,
      preferLast: approximate,
    );
    if (found is! int) return found;
    return (horizontal
            ? grid.read(index - 1, found)
            : grid.read(found, index - 1)) ??
        0;
  }

  static Object? _lookup(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length < 2 || args.length > 3) return invalid;
    final key = args[0].eval(ctx) ?? 0;
    if (key is FormulaErrorValue) return key;
    final grid = _LookupGrid.resolve(args[1], ctx);
    if (grid is! _LookupGrid) return grid;
    if (args.length == 2) {
      final horizontal = grid.width > grid.height;
      final found = _linear(
        key,
        grid,
        horizontal: horizontal,
        match: -1,
        preferLast: true,
      );
      if (found is! int) return found;
      return (horizontal
              ? grid.read(grid.height - 1, found)
              : grid.read(found, grid.width - 1)) ??
          0;
    }
    final result = _LookupGrid.resolve(args[2], ctx);
    if (result is! _LookupGrid) return result;
    if (!grid.isVector || !result.isVector) return missing;
    final found = _linear(
      key,
      grid,
      horizontal: grid.height == 1,
      match: -1,
      preferLast: true,
    );
    if (found is! int) return found;
    return found < result.length ? result.at(found) ?? 0 : missing;
  }

  static Object? _matchOrXLookup(
    String name,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    final lookup = name == 'XLOOKUP';
    final legacy = name == 'MATCH';
    final matchIndex = lookup ? 4 : 2;
    if (args.length < (lookup ? 3 : 2) ||
        args.length >
            (lookup
                ? 6
                : legacy
                ? 3
                : 4)) {
      return invalid;
    }
    final keyValue = args[0].eval(ctx);
    if (keyValue is FormulaErrorValue) return keyValue;
    if (keyValue is List || keyValue is FormulaSpill) {
      return const FormulaErrorValue('#VALUE!', isUnsupported: true);
    }
    final key = legacy ? keyValue ?? 0 : keyValue;
    final grid = _LookupGrid.resolve(args[1], ctx);
    if (grid is! _LookupGrid) return grid;
    if (!grid.isVector) return lookup ? invalid : missing;

    final matchValue = args.length > matchIndex
        ? args[matchIndex].eval(ctx)
        : null;
    final searchValue = args.length > matchIndex + 1
        ? args[matchIndex + 1].eval(ctx)
        : null;
    if (matchValue is FormulaErrorValue) return matchValue;
    if (searchValue is FormulaErrorValue) return searchValue;
    final match = _integer(matchValue, whenEmpty: legacy ? 1 : 0);
    final search = _integer(searchValue, whenEmpty: 1);
    if (match == null || search == null) return invalid;
    if (legacy && !const {-1, 0, 1}.contains(match)) return missing;
    if (!const {-2, -1, 1, 2}.contains(search)) return invalid;
    // Regex lookup is a newer Excel mode. Preserve authored caches when a
    // text pattern needs a matcher with Excel's regular-expression semantics.
    if (!legacy && match == 3 && key is String) {
      return const FormulaErrorValue('#VALUE!', isUnsupported: true);
    }
    if (!legacy && !const {-1, 0, 1, 2, 3}.contains(match)) return invalid;

    _LookupGrid? result;
    if (lookup) {
      final array = _LookupGrid.resolve(args[2], ctx);
      if (array is! _LookupGrid) return array;
      if (grid.width == 1
          ? grid.height != array.height
          : grid.width != array.width) {
        return invalid;
      }
      result = array;
    }
    final effectiveMatch = legacy
        ? (match == 0 ? 2 : -match)
        : (match == 3 ? 0 : match);
    final found = search.abs() == 2 && effectiveMatch != 2
        ? _binary(key, grid, effectiveMatch, descending: search < 0)
        : _linear(
            key,
            grid,
            horizontal: grid.height == 1,
            match: effectiveMatch,
            reverse: search < 0,
            preferLast: legacy && match == 1,
            preferLastApproximate: legacy && match == -1,
          );
    if (found is! int) {
      if (identical(found, missing) && lookup && args.length > 3) {
        return args[3].eval(ctx) ?? 0;
      }
      return found;
    }
    if (result == null) return found + 1;
    return grid.width == 1
        ? result.output(ctx, found, 0, 1, result.width)
        : result.output(ctx, 0, found, result.height, 1);
  }

  /// Orders Excel's numeric, text, logical and empty domains independently.
  /// A number and increasingly numeric-looking text remain distinct in lookup.
  static int _type(Object? value) => switch (value) {
    num() => 0,
    String() => 1,
    bool() => 2,
    null => 3,
    _ => 4,
  };

  static int _compare(Object? a, Object? b) {
    final type = _type(a).compareTo(_type(b));
    if (type != 0) return type;
    if (a is num && b is num) return a == b ? 0 : a.compareTo(b);
    if (a is String && b is String) {
      return compareOfficeText(a, b);
    }
    if (a is bool && b is bool) return a == b ? 0 : (a ? 1 : -1);
    return 0;
  }

  static Object _linear(
    Object? key,
    _LookupGrid grid, {
    required bool horizontal,
    required int match,
    bool reverse = false,
    bool preferLast = false,
    bool preferLastApproximate = false,
  }) {
    final wildcard = match == 2 && key is String
        ? FormulaFunctions._criterionWildcard(key.toLowerCase())
        : null;
    int? best;
    Object? bestValue;
    for (final offset in grid.linePositions(
      horizontal: horizontal,
      reverse: reverse,
      skipEmpty: key != null,
    )) {
      final value = horizontal ? grid.read(0, offset) : grid.read(offset, 0);
      if (value is FormulaErrorValue) {
        if (value.isUnsupported) return value;
        continue;
      }
      if (_type(value) != _type(key)) continue;
      if (wildcard != null) {
        if (value is String && wildcard(value.toLowerCase())) return offset;
        continue;
      }
      final order = _compare(value, key);
      if (order == 0 && !preferLast) return offset;
      if (!(order == 0 ||
          (match == -1 && order < 0) ||
          (match == 1 && order > 0))) {
        continue;
      }
      if (best != null) {
        final againstBest = _compare(value, bestValue);
        if (againstBest == 0
            ? !preferLast && !preferLastApproximate
            : (match == -1 ? againstBest < 0 : againstBest > 0)) {
          continue;
        }
      }
      best = offset;
      bestValue = value;
    }
    return best ?? missing;
  }

  static Object _binary(
    Object? key,
    _LookupGrid grid,
    int match, {
    required bool descending,
  }) {
    int physical(int i) => descending ? grid.length - 1 - i : i;
    var low = 0;
    var high = grid.length;
    while (low < high) {
      final middle = low + (high - low) ~/ 2;
      final value = grid.at(physical(middle));
      if (value is FormulaErrorValue && value.isUnsupported) return value;
      if (_compare(value, key) < 0) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    if (low < grid.length) {
      final value = grid.at(physical(low));
      if (value is FormulaErrorValue && value.isUnsupported) return value;
      if (_type(value) == _type(key) &&
          (_compare(value, key) == 0 || match == 1)) {
        return physical(low);
      }
    }
    if (match == -1 && low > 0) {
      final value = grid.at(physical(low - 1));
      if (value is FormulaErrorValue && value.isUnsupported) return value;
      if (_type(value) == _type(key)) return physical(low - 1);
    }
    return missing;
  }
}
