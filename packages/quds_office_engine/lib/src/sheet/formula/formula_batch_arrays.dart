part of 'formula_functions.dart';

abstract final class _BatchArrays {
  static const functions = {
    'VSTACK',
    'HSTACK',
    'TAKE',
    'DROP',
    'CHOOSEROWS',
    'CHOOSECOLS',
    'TOCOL',
    'TOROW',
    'WRAPROWS',
    'WRAPCOLS',
    'EXPAND',
    'SORTBY',
  };
  static const _outOfBounds = FormulaErrorValue('#NUM!');

  static Object? call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final (min, max) = switch (name) {
      'VSTACK' || 'HSTACK' => (1, 254),
      'CHOOSEROWS' || 'CHOOSECOLS' => (2, 255),
      'SORTBY' => (2, 255),
      'TAKE' || 'DROP' || 'WRAPROWS' || 'WRAPCOLS' => (2, 3),
      'TOCOL' || 'TOROW' => (1, 3),
      'EXPAND' => (2, 4),
      _ => throw ArgumentError.value(name, 'name'),
    };
    if (args.length < min || args.length > max) return _invalidArrayArgument;
    if (args.first case LiteralNode(value: null)) return _invalidArrayArgument;
    final values = [for (final arg in args) evaluateArrayOperand(arg, ctx)];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;

    if (name == 'VSTACK' || name == 'HSTACK') {
      return _stack(values, ctx, vertical: name == 'VSTACK');
    }
    final rows = _arrayRows(values.first);
    if (rows.isEmpty || rows.first.isEmpty) return _emptyArray;
    return switch (name) {
      'TAKE' || 'DROP' => _slice(rows, values, ctx, take: name == 'TAKE'),
      'CHOOSEROWS' || 'CHOOSECOLS' => _choose(
        rows,
        values,
        ctx,
        byColumn: name == 'CHOOSECOLS',
      ),
      'TOCOL' ||
      'TOROW' => _flatten(rows, values, ctx, vertical: name == 'TOCOL'),
      'WRAPROWS' ||
      'WRAPCOLS' => _wrap(rows, values, ctx, byColumn: name == 'WRAPCOLS'),
      'EXPAND' => _expand(rows, values, ctx),
      'SORTBY' => _sortBy(rows, values, ctx),
      _ => throw ArgumentError.value(name, 'name'),
    };
  }

  static Object? _stack(
    List<Object?> values,
    FormulaContext ctx, {
    required bool vertical,
  }) {
    final arrays = values.map(_arrayRows).toList();
    var height = 0;
    var width = 0;
    for (final array in arrays) {
      if (array.isEmpty || array.first.isEmpty) return _emptyArray;
      height = vertical
          ? height + array.length
          : math.max(height, array.length);
      width = vertical
          ? math.max(width, array.first.length)
          : width + array.first.length;
    }
    if (!_fitsSheet(height, width)) return _outOfBounds;
    ctx.budget?.spendRange(height * width);
    return FormulaSpill(
      vertical
          ? [
              for (final array in arrays)
                for (final row in array)
                  [
                    for (var c = 0; c < width; c++)
                      if (c < row.length) row[c] ?? 0 else _noMatch,
                  ],
            ]
          : [
              for (var r = 0; r < height; r++)
                [
                  for (final array in arrays)
                    if (r < array.length)
                      for (final value in array[r]) value ?? 0
                    else
                      for (var c = 0; c < array.first.length; c++) _noMatch,
                ],
            ],
    );
  }

  static Object? _slice(
    List<List<Object?>> rows,
    List<Object?> values,
    FormulaContext ctx, {
    required bool take,
  }) {
    final error = values.skip(1).whereType<FormulaErrorValue>().firstOrNull;
    if (error != null) return error;
    final rowCount = _arrayInteger(values[1] ?? (take ? rows.length : 0));
    final columnCount = _arrayInteger(
      _at(values, 2) ?? (take ? rows.first.length : 0),
    );
    if (rowCount == null || columnCount == null) return _invalidArrayArgument;

    final (r, height) = _axisSlice(rows.length, rowCount, take);
    final (c, width) = _axisSlice(rows.first.length, columnCount, take);
    return _grid(ctx, height, width, (y, x) => rows[r + y][c + x]);
  }

  static (int, int) _axisSlice(int axisLength, int count, bool take) {
    final size = count.clamp(-axisLength, axisLength).abs();
    if (take) return (count < 0 ? axisLength - size : 0, size);
    return (count > 0 ? size : 0, axisLength - size);
  }

  static Object? _choose(
    List<List<Object?>> rows,
    List<Object?> values,
    FormulaContext ctx, {
    required bool byColumn,
  }) {
    final length = byColumn ? rows.first.length : rows.length;
    final indices = <int>[];
    for (final value in values.skip(1)) {
      for (final item in flattenValues(value)) {
        if (item is FormulaErrorValue) return item;
        final index = _arrayInteger(item);
        if (index == null || index == 0 || index < -length || index > length) {
          return _invalidArrayArgument;
        }
        indices.add(index > 0 ? index - 1 : length + index);
      }
    }
    return byColumn
        ? _grid(ctx, rows.length, indices.length, (r, c) => rows[r][indices[c]])
        : _grid(
            ctx,
            indices.length,
            rows.first.length,
            (r, c) => rows[indices[r]][c],
          );
  }

  static Object? _flatten(
    List<List<Object?>> rows,
    List<Object?> values,
    FormulaContext ctx, {
    required bool vertical,
  }) {
    final error = values.skip(1).whereType<FormulaErrorValue>().firstOrNull;
    if (error != null) return error;
    final ignore = _arrayInteger(_at(values, 1) ?? 0);
    final byColumn = FormulaFunctions._logicalScalar(_at(values, 2));
    if (ignore == null || ignore < 0 || ignore > 3 || byColumn == null) {
      return _invalidArrayArgument;
    }
    final height = rows.length;
    final width = rows.first.length;
    final selected = <Object?>[];
    final limit = vertical
        ? SmlWorksheet.excelRowCount
        : SmlWorksheet.excelColumnCount;
    for (var i = 0; i < height * width; i++) {
      final value = byColumn
          ? rows[i % height][i ~/ height]
          : rows[i ~/ width][i % width];
      if ((value == null && (ignore & 1) != 0) ||
          (value is FormulaErrorValue && (ignore & 2) != 0)) {
        continue;
      }
      if (selected.length == limit) return _outOfBounds;
      selected.add(value);
    }
    return vertical
        ? _grid(ctx, selected.length, 1, (r, c) => selected[r])
        : _grid(ctx, 1, selected.length, (r, c) => selected[c]);
  }

  static Object? _wrap(
    List<List<Object?>> rows,
    List<Object?> values,
    FormulaContext ctx, {
    required bool byColumn,
  }) {
    if (rows.length != 1 && rows.first.length != 1) {
      return _invalidArrayArgument;
    }
    final countValue = values[1];
    if (countValue is FormulaErrorValue) return countValue;
    final count = _arrayInteger(countValue);
    if (count == null) return _invalidArrayArgument;
    if (count < 1) return _outOfBounds;
    final List<Object?> vector = rows.length == 1
        ? rows.single
        : [for (final row in rows) row.single];
    final span = math.min(count, vector.length);
    final bands = (vector.length + span - 1) ~/ span;
    final pad = _at(values, 2) ?? _noMatch;
    if (pad is FormulaSpill || pad is List) return _invalidArrayArgument;

    return _grid(ctx, byColumn ? span : bands, byColumn ? bands : span, (r, c) {
      final index = byColumn ? c * span + r : r * span + c;
      return index < vector.length ? vector[index] : pad;
    });
  }

  static Object? _expand(
    List<List<Object?>> rows,
    List<Object?> values,
    FormulaContext ctx,
  ) {
    final rowArg = values[1];
    final colArg = _at(values, 2);
    if (rowArg is FormulaErrorValue) return rowArg;
    if (colArg is FormulaErrorValue) return colArg;
    final height = _arrayInteger(rowArg ?? rows.length);
    final width = _arrayInteger(colArg ?? rows.first.length);
    final pad = _at(values, 3) ?? _noMatch;
    if (height == null ||
        width == null ||
        height < rows.length ||
        width < rows.first.length ||
        pad is FormulaSpill ||
        pad is List) {
      return _invalidArrayArgument;
    }
    return _grid(ctx, height, width, (r, c) {
      return r < rows.length && c < rows.first.length ? rows[r][c] : pad;
    });
  }

  static Object? _sortBy(
    List<List<Object?>> rows,
    List<Object?> values,
    FormulaContext ctx,
  ) {
    final height = rows.length;
    final width = rows.first.length;
    final keys = <(List<Object?>, int)>[];
    bool? byColumn;
    for (var i = 1; i < values.length; i += 2) {
      final key = values[i];
      final order = _at(values, i + 1) ?? 1;
      if (key is FormulaErrorValue) return key;
      if (order is FormulaErrorValue) return order;
      if (order is List || order is FormulaSpill) return _invalidArrayArgument;
      final direction = asFormulaNumber(order);
      if (direction != 1 && direction != -1) return _invalidArrayArgument;
      final keyRows = _arrayRows(key);
      if (keyRows.isEmpty || keyRows.first.isEmpty) {
        return _invalidArrayArgument;
      }
      final keyHeight = keyRows.length;
      final keyWidth = keyRows.first.length;
      final matchesRows = keyWidth == 1 && keyHeight == height;
      final matchesColumns = keyHeight == 1 && keyWidth == width;
      byColumn ??= !matchesRows;
      if (byColumn ? !matchesColumns : !matchesRows) {
        return _invalidArrayArgument;
      }
      final keyValues = byColumn
          ? keyRows.single
          : [for (final row in keyRows) row.single];
      keys.add((keyValues, direction!.toInt()));
    }

    final columns = byColumn!;
    final indices = List.generate(columns ? width : height, (i) => i);
    indices.sort((a, b) {
      for (final (key, direction) in keys) {
        final comparison = _sortArrayValue(key[a], key[b], direction);
        if (comparison != 0) return comparison;
      }
      return a.compareTo(b);
    });
    return _grid(ctx, height, width, (r, c) {
      return columns ? rows[r][indices[c]] : rows[indices[r]][c];
    });
  }

  static Object? _at(List<Object?> values, int index) =>
      index < values.length ? values[index] : null;

  static bool _fitsSheet(int height, int width) =>
      height <= SmlWorksheet.excelRowCount &&
      width <= SmlWorksheet.excelColumnCount;

  static Object _grid(
    FormulaContext ctx,
    int height,
    int width,
    Object? Function(int, int) cell,
  ) {
    if (height == 0 || width == 0) return _emptyArray;
    if (!_fitsSheet(height, width)) return _outOfBounds;
    ctx.budget?.spendRange(height * width);
    return FormulaSpill([
      for (var r = 0; r < height; r++)
        [for (var c = 0; c < width; c++) cell(r, c) ?? 0],
    ]);
  }
}
