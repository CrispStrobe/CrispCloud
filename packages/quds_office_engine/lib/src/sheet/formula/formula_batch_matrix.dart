part of 'formula_functions.dart';

abstract final class _BatchMatrix {
  static const spillFunctions = {
    'MMULT',
    'MUNIT',
    'MINVERSE',
    'FREQUENCY',
    'MODE.MULT',
  };
  static const functions = {
    ...spillFunctions,
    'MDETERM',
    'SUMXMY2',
    'COMBIN',
    'COMBINA',
    'PERMUT',
    'PERMUTATIONA',
    'MULTINOMIAL',
  };

  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _divisionError = FormulaErrorValue('#DIV/0!');
  static const _numberError = FormulaErrorValue('#NUM!');
  static const _notAvailable = FormulaErrorValue('#N/A');

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final (min, max) = switch (name) {
      'MUNIT' || 'MDETERM' || 'MINVERSE' => (1, 1),
      'MULTINOMIAL' || 'MODE.MULT' => (1, 255),
      _ => (2, 2),
    };
    if (args.length < min || args.length > max) return _valueError;
    return switch (name) {
      'MUNIT' => _unit(args.single, ctx),
      'MMULT' => _multiply(args, ctx),
      'MDETERM' || 'MINVERSE' => _squareMatrix(name, args.single, ctx),
      'FREQUENCY' => _frequency(args, ctx),
      'MODE.MULT' => _modes(args, ctx),
      'SUMXMY2' => _sumSquaredDifferences(args, ctx),
      'MULTINOMIAL' => _multinomial(args, ctx),
      _ => _combinatorics(name, args, ctx),
    };
  }

  static Object _unit(FormulaNode dimension, FormulaContext ctx) {
    final count = _integer(dimension.eval(ctx));
    if (count is! double) return count;
    if (count < 1) return _valueError;
    if (count > SmlWorksheet.excelColumnCount) return _numberError;
    final n = count.toInt();
    ctx.budget?.spendRange(n * n);
    return FormulaSpill([
      for (var r = 0; r < n; r++) [for (var c = 0; c < n; c++) r == c ? 1 : 0],
    ]);
  }

  static Object _numericMatrix(Object? value) {
    final rows = _arrayRows(value);
    final unsupported = FormulaErrorValue.unsupportedIn(value);
    if (unsupported != null) return unsupported;
    final columns = rows.firstOrNull?.length ?? 0;
    if (columns == 0 || rows.any((row) => row.length != columns)) {
      return _valueError;
    }
    for (final row in rows) {
      for (final cell in row) {
        if (cell is FormulaErrorValue) return cell;
        if (cell is! num) return _valueError;
      }
    }
    return [
      for (final row in rows)
        [for (final cell in row) (cell as num).toDouble()],
    ];
  }

  static Object _multiply(List<FormulaNode> args, FormulaContext ctx) {
    final operands = [for (final arg in args) evaluateArrayOperand(arg, ctx)];
    final unsupported = FormulaErrorValue.unsupportedIn(operands);
    if (unsupported != null) return unsupported;
    final left = _numericMatrix(operands[0]);
    if (left is! List<List<double>>) return left;
    final right = _numericMatrix(operands[1]);
    if (right is! List<List<double>>) return right;
    final height = left.length;
    final width = right.first.length;
    if (left.first.length != right.length) return _valueError;
    if (height > SmlWorksheet.excelRowCount ||
        width > SmlWorksheet.excelColumnCount) {
      return _numberError;
    }
    ctx.budget?.spendRange(height * width * (right.length + 1));
    Object dot(int y, int x) {
      var total = 0.0;
      for (var i = 0; i < right.length; i++) {
        total += left[y][i] * right[i][x];
      }
      return total.isFinite ? total : _numberError;
    }

    return FormulaSpill([
      for (var r = 0; r < height; r++)
        [for (var c = 0; c < width; c++) dot(r, c)],
    ]);
  }

  static Object _squareMatrix(
    String name,
    FormulaNode arg,
    FormulaContext ctx,
  ) {
    final cells = _numericMatrix(evaluateArrayOperand(arg, ctx));
    if (cells is! List<List<double>>) return cells;
    final n = cells.length;
    if (n != cells.first.length) return _valueError;
    final inverse = name == 'MINVERSE';
    ctx.budget?.spendRange(
      inverse ? 2 * n * n * (n + 1) : n * n * (n + 1) ~/ 3,
    );
    return inverse ? _inverse(cells) : _determinant(cells);
  }

  static int _pivot(List<List<double>> matrix, int col) {
    var pivot = col;
    for (var r = col + 1; r < matrix.length; r++) {
      if (matrix[r][col].abs() > matrix[pivot][col].abs()) pivot = r;
    }
    if (pivot != col) {
      final original = matrix[col];
      matrix[col] = matrix[pivot];
      matrix[pivot] = original;
    }
    return pivot;
  }

  static Object _determinant(List<List<double>> matrix) {
    var sign = 1;
    var product = 1.0;
    var logMagnitude = 0.0;
    for (var col = 0; col < matrix.length; col++) {
      if (_pivot(matrix, col) != col) sign = -sign;
      final pivot = matrix[col][col];
      if (pivot == 0) return 0;
      if (!pivot.isFinite) return _numberError;
      product *= pivot.abs();
      logMagnitude += math.log(pivot.abs());
      if (pivot.isNegative) sign = -sign;
      for (var r = col + 1; r < matrix.length; r++) {
        final factor = matrix[r][col] / pivot;
        for (var c = col + 1; c < matrix.length; c++) {
          matrix[r][c] -= factor * matrix[col][c];
        }
      }
    }
    // A mix of small and large pivots may underflow or overflow temporarily.
    final magnitude = product == 0 || !product.isFinite
        ? math.exp(logMagnitude)
        : product;
    return magnitude.isFinite ? sign * magnitude : _numberError;
  }

  static Object _inverse(List<List<double>> matrix) {
    final n = matrix.length;
    for (var r = 0; r < n; r++) {
      matrix[r].addAll([for (var c = 0; c < n; c++) r == c ? 1.0 : 0.0]);
    }
    for (var col = 0; col < n; col++) {
      _pivot(matrix, col);
      final pivot = matrix[col][col];
      if (pivot == 0 || !pivot.isFinite) return _numberError;
      for (var c = col + 1; c < 2 * n; c++) {
        matrix[col][c] /= pivot;
      }
      matrix[col][col] = 1;
      for (var r = 0; r < n; r++) {
        if (r == col) continue;
        final factor = matrix[r][col];
        if (factor == 0) continue;
        for (var c = col + 1; c < 2 * n; c++) {
          matrix[r][c] -= factor * matrix[col][c];
        }
        matrix[r][col] = 0;
      }
    }

    final inverse = [for (final row in matrix) row.sublist(n)];
    return inverse.any((row) => row.any((value) => !value.isFinite))
        ? _numberError
        : FormulaSpill(inverse);
  }

  static Object _frequency(List<FormulaNode> args, FormulaContext ctx) {
    final data = _BatchStatistics._arrayNumbers(args[0], ctx);
    final binsNode = args[1];
    final binsArgument = binsNode is WholeAxisRangeNode
        ? binsNode.sparseValues(ctx, numericOnly: false)
        : evaluateArrayOperand(binsNode, ctx);
    final unsupported = FormulaErrorValue.unsupportedIn([data, binsArgument]);
    if (unsupported != null) return unsupported;
    if (data is! List<double>) return data;
    if (binsArgument is FormulaErrorValue) return binsArgument;
    final bins = <double>[
      for (final item in flattenValues(binsArgument))
        if (item is num) item.toDouble() else if (item is bool) 0.0,
    ];
    if (bins.length >= SmlWorksheet.excelRowCount) return _numberError;

    // Counters retain the supplied bin order, with tied bounds assigned to the
    // earliest occurrence. A sorted index lets each sample cost O(log bins).
    ctx.budget?.spendRange(2 * (bins.length + 1));
    final order = List.generate(bins.length, (index) => index)
      ..sort((a, b) {
        final comparison = bins[a].compareTo(bins[b]);
        return comparison == 0 ? a.compareTo(b) : comparison;
      });
    final frequencies = List.filled(bins.length + 1, 0);
    for (final value in data) {
      var low = 0;
      var high = order.length;
      while (low < high) {
        final mid = (low + high) ~/ 2;
        if (bins[order[mid]] < value) {
          low = mid + 1;
        } else {
          high = mid;
        }
      }
      frequencies[low == order.length ? bins.length : order[low]]++;
    }
    return FormulaSpill([
      for (final count in frequencies) [count],
    ]);
  }

  static Object _modes(List<FormulaNode> args, FormulaContext ctx) {
    final counts = <double, int>{};
    var highestCount = 1;
    FormulaErrorValue? firstError;
    for (final arg in args) {
      final value = _BatchStatistics._evaluateData(arg, ctx);
      final unsupported = FormulaErrorValue.unsupportedIn(value);
      if (unsupported != null) return unsupported;
      final reference =
          value is List ||
          value is FormulaSpill ||
          FormulaFunctions._isReferenceArgument(arg, ctx);
      for (final item in flattenValues(value)) {
        if (item is FormulaErrorValue) {
          firstError ??= item;
          continue;
        }
        if (item is! num) {
          if (!reference && item is String && asFormulaNumber(item) == null) {
            firstError ??= _valueError;
          }
          continue;
        }
        final number = item.toDouble();
        final count = (counts[number] ?? 0) + 1;
        counts[number] = count;
        highestCount = math.max(highestCount, count);
      }
    }
    if (firstError != null) return firstError;
    if (highestCount == 1) return _notAvailable;
    final modes = counts.entries
        .where((entry) => entry.value == highestCount)
        .map((entry) => entry.key)
        .toList();
    if (modes.length > SmlWorksheet.excelRowCount) return _numberError;
    ctx.budget?.spendRange(modes.length);
    return FormulaSpill([
      for (final value in modes) [value],
    ]);
  }

  static Object _sumSquaredDifferences(
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    final values = [for (final arg in args) evaluateArrayOperand(arg, ctx)];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;
    final x = flattenValues(values[0]);
    final y = flattenValues(values[1]);
    if (x.length != y.length) return _notAvailable;
    var total = 0.0;
    var hasPair = false;
    for (var index = 0; index < x.length; index++) {
      final a = x[index];
      final b = y[index];
      if (a is FormulaErrorValue) return a;
      if (b is FormulaErrorValue) return b;
      if (a is! num || b is! num) continue;
      final difference = a.toDouble() - b.toDouble();
      total += difference * difference;
      hasPair = true;
    }
    if (!hasPair) return _divisionError;
    return total.isFinite ? total : _numberError;
  }

  static Object _integer(Object? value) {
    if (value is FormulaErrorValue) return value;
    if (value is FormulaSpill || value is List) {
      return FormulaErrorValue.unsupportedIn(value) ?? _valueError;
    }
    final number = value == null ? 0.0 : asFormulaNumber(value);
    if (number == null) return _valueError;
    return number.isFinite ? number.truncateToDouble() : _numberError;
  }

  static Object _combinatorics(
    String name,
    List<FormulaNode> args,
    FormulaContext ctx,
  ) {
    final values = [for (final arg in args) _integer(arg.eval(ctx))];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;
    final (total, chosen) = (values.first, values.last);
    if (total is! double) return total;
    if (chosen is! double) return chosen;
    if (total < 0 || chosen < 0) return _numberError;
    if ((name == 'PERMUT' || name == 'COMBIN') && chosen > total) {
      return _numberError;
    }
    if (chosen == 0) return 1;
    if (total == 0) return name == 'PERMUTATIONA' ? 0 : _numberError;

    final result = switch (name) {
      'COMBIN' => _choose(
        math.max(chosen, total - chosen),
        math.min(chosen, total - chosen),
      ),
      'COMBINA' => _choose(
        math.max(total - 1, chosen),
        math.min(total - 1, chosen),
      ),
      'PERMUT' => _permutations(total, chosen),
      _ => math.pow(total, chosen).toDouble(),
    };
    return result.isFinite ? _count(result) : _numberError;
  }

  // (others + chosen) choose chosen, with the smaller term used for iteration.
  static double _choose(double others, double chosen) {
    var product = 1.0;
    for (var i = 1; i <= chosen; i++) {
      product *= (others + i) / i;
      // Since chosen <= others, every factor is >= 2. Overflow bounds the
      // loop even when both worksheet arguments are enormous.
      if (!product.isFinite) break;
    }
    return product;
  }

  static double _permutations(double total, double chosen) {
    var product = 1.0;
    for (var i = 0; i < chosen; i++) {
      product *= total - i;
      if (!product.isFinite) break;
    }
    return product;
  }

  static double _count(double value) =>
      value < 9007199254740992 ? value.roundToDouble() : value;

  static Object _multinomial(List<FormulaNode> args, FormulaContext ctx) {
    final values = [
      for (final arg in args) _BatchStatistics._evaluateData(arg, ctx),
    ];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;

    // Form the ratio using binomial coefficients so rounding errors in large
    // factorials do not propagate through division.
    var sum = 0.0;
    var result = 1.0;
    for (final argument in values) {
      for (final item in flattenValues(argument)) {
        if (item is FormulaErrorValue) return item;
        if (item is bool) return _valueError;
        final number = item == null ? 0.0 : asFormulaNumber(item);
        if (number == null) return _valueError;
        if (!number.isFinite || number < 0) return _numberError;
        final count = number.truncateToDouble();
        // Excel reports #NUM! when the numerator factorial cannot fit.
        if (sum + count > 170) return _numberError;
        result *= _choose(math.max(sum, count), math.min(sum, count));
        sum += count;
      }
    }
    return _count(result);
  }
}
