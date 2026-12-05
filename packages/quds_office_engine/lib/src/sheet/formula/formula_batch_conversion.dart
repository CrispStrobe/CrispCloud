part of 'formula_functions.dart';

abstract final class _BatchConversion {
  static const functions = {
    'ISFORMULA',
    'ISREF',
    'ISEVEN',
    'ISODD',
    'ERROR.TYPE',
    'ARABIC',
    'ROMAN',
    'BIN2DEC',
    'DEC2BIN',
    'DEC2HEX',
    'HEX2DEC',
    'DEC2OCT',
  };

  static const _invalid = FormulaErrorValue('#VALUE!');
  static const _numberError = FormulaErrorValue('#NUM!');
  static const _referenceError = FormulaErrorValue('#REF!');
  static const _missing = FormulaErrorValue('#N/A');

  static Object? call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final hasOptionalArgument =
        name == 'ROMAN' ||
        name == 'DEC2BIN' ||
        name == 'DEC2HEX' ||
        name == 'DEC2OCT';
    if (args.isEmpty || args.length > (hasOptionalArgument ? 2 : 1)) {
      return _invalid;
    }
    if (name == 'ISREF' || name == 'ISFORMULA') {
      final target = _reference(args.single, ctx);
      if (target is FormulaErrorValue && target.isUnsupported) return target;
      if (name == 'ISREF') {
        return target is ({SmlRange range, SmlWorksheet sheet});
      }
      if (target is FormulaErrorValue) return target;
      if (target is! ({SmlRange range, SmlWorksheet sheet})) return _invalid;
      final cell = target.sheet.cellOrNull(
        SmlCellRef(target.range.minCol, target.range.minRow),
      );
      return cell?.formula?.isNotEmpty ?? false;
    }

    final value = name == 'ERROR.TYPE'
        ? evaluateArrayOperand(args.first, ctx)
        : args.first.eval(ctx);
    final unsupported = FormulaErrorValue.unsupportedIn(value);
    if (unsupported != null) return unsupported;
    if (name == 'ERROR.TYPE') {
      if (value is FormulaSpill) {
        return FormulaSpill([
          for (final row in value.rows) row.map(_errorType).toList(),
        ]);
      }
      return _errorType(value);
    }
    if (value is FormulaErrorValue) return value;
    if (value is List || value is FormulaSpill) return _invalid;

    // Evaluate the argument once and carry typed errors out of optional slots.
    final argument = args.length == 2 ? args[1].eval(ctx) : null;
    final argumentError = FormulaErrorValue.unsupportedIn(argument);
    if (argumentError != null) return argumentError;
    if (argument is FormulaErrorValue) return argument;

    return switch (name) {
      'ISEVEN' => _parity(value, even: true),
      'ISODD' => _parity(value, even: false),
      'ARABIC' => _arabic(value, ctx),
      'ROMAN' => _roman(value, argument, ctx),
      'BIN2DEC' => _fromBase(value, 2, 1024),
      'HEX2DEC' => _fromBase(value, 16, 1099511627776),
      'DEC2BIN' => _toBase(value, argument, 2, 1024, ctx),
      'DEC2OCT' => _toBase(value, argument, 8, 1073741824, ctx),
      'DEC2HEX' => _toBase(value, argument, 16, 1099511627776, ctx),
      _ => throw StateError('Unknown conversion function'),
    };
  }

  static Object _errorType(Object? value) => value is FormulaErrorValue
      ? _errorTypes[value.code] ?? _missing
      : _missing;

  static const _errorTypes = {
    '#NULL!': 1,
    '#DIV/0!': 2,
    '#VALUE!': 3,
    '#REF!': 4,
    '#NAME?': 5,
    '#NUM!': 6,
    '#N/A': 7,
    '#GETTING_DATA': 8,
    '#SPILL!': 9,
    '#CALC!': 14,
  };

  static Object? _reference(FormulaNode node, FormulaContext ctx) {
    if (node is CallNode) {
      final name = FormulaFunctions.stripFutureFunctionPrefix(
        node.name.toUpperCase(),
      );
      if (name == 'INDEX') return _indexReference(node.args, ctx);
      if (name == 'IF' && node.args.length >= 2 && node.args.length <= 3) {
        final condition = node.args.first.eval(ctx);
        final unsupported = FormulaErrorValue.unsupportedIn(condition);
        if (unsupported != null) return unsupported;
        if (condition is FormulaErrorValue) return condition;
        if (condition is List || condition is FormulaSpill) return _invalid;
        final selected = FormulaFunctions._truth(condition) ? 1 : 2;
        return selected < node.args.length
            ? _reference(node.args[selected], ctx)
            : null;
      }
      final target = switch (name) {
        'OFFSET' when node.args.length >= 3 && node.args.length <= 5 =>
          FormulaFunctions._offsetTarget(ctx, node.args),
        'INDIRECT' when node.args.isNotEmpty && node.args.length <= 2 =>
          FormulaFunctions._indirectTarget(ctx, [
            for (final arg in node.args) arg.eval(ctx),
          ], allowWholeAxis: true),
        _ => null,
      };
      return target is FormulaNode ? _reference(target, ctx) : target;
    }
    if (node is NamedRangeNode) {
      if (node.sheetName == null) {
        if (ctx.lets.containsKey(node.name.toUpperCase())) return null;
        final table = SmlTable.resolveRef(ctx.sheet, node.name);
        if (table != null) return (range: table, sheet: ctx.sheet);
      }
      final definition = node.resolve(ctx.workbook, ctx.sheet);
      return definition is SmlNamedRange
          ? FormulaFunctions._onWorksheet(
              ctx,
              definition.range,
              definition.sheetName,
            )
          : null;
    }
    if (node case LiteralNode(value: final FormulaErrorValue error)) {
      return error.code == '#REF!' ? error : null;
    }
    if (node is CellNode && !FormulaFunctions._validCell(node.ref) ||
        node is RangeNode &&
            (!FormulaFunctions._validCell(node.range.start) ||
                !FormulaFunctions._validCell(node.range.end))) {
      return _referenceError;
    }
    return FormulaFunctions._conditionalRange(ctx, node);
  }

  static Object? _indexReference(List<FormulaNode> args, FormulaContext ctx) {
    if (args.length < 2 || args.length > 4) return _invalid;
    final source = _reference(args[0], ctx);
    if (source is! ({SmlRange range, SmlWorksheet sheet})) return source;
    final rowValue = args[1].eval(ctx);
    final colValue = args.length >= 3 ? args[2].eval(ctx) : null;
    final areaValue = args.length == 4 ? args[3].eval(ctx) : null;
    for (final value in [rowValue, colValue, areaValue]) {
      if (value is FormulaErrorValue) return value;
    }
    var row = _FormulaLookups._integer(rowValue, whenEmpty: 0);
    var col = _FormulaLookups._integer(colValue, whenEmpty: 0);
    final area = _FormulaLookups._integer(areaValue, whenEmpty: 1);
    if (row == null || col == null || area == null) return _invalid;
    final range = source.range;
    final height = range.maxRow - range.minRow + 1;
    final width = range.maxCol - range.minCol + 1;
    if (args.length == 2 && height == 1) {
      col = row;
      row = 1;
    } else if (args.length == 2) {
      if (width != 1) return _referenceError;
      col = 1;
    }
    if (area != 1 || row < 0 || col < 0 || row > height || col > width) {
      return _referenceError;
    }
    final rowStart = range.minRow + (row == 0 ? 0 : row - 1);
    final colStart = range.minCol + (col == 0 ? 0 : col - 1);
    return (
      range: SmlRange(
        SmlCellRef(colStart, rowStart),
        SmlCellRef(
          col == 0 ? range.maxCol : colStart,
          row == 0 ? range.maxRow : rowStart,
        ),
      ),
      sheet: source.sheet,
    );
  }

  static double? _finiteNumber(Object? value) {
    if (value == null) return 0;
    if (value is List || value is FormulaSpill) return null;
    final number = asFormulaNumber(value);
    return number != null && number.isFinite ? number : null;
  }

  static Object _parity(Object? value, {required bool even}) {
    if (value is bool) return _invalid;
    final number = _finiteNumber(value);
    if (number == null) return _invalid;
    // Keep the calculation in double precision until the bounded remainder.
    // Converting an unbounded Excel number to a Dart int can overflow.
    return (number.truncateToDouble() % 2 == 0) == even;
  }

  static const _romanDigits = {
    'M': 1000,
    'D': 500,
    'C': 100,
    'L': 50,
    'X': 10,
    'V': 5,
    'I': 1,
  };
  static final _romanPattern = RegExp(r'^-?[MDCLXVI]+$');

  static Object _arabic(Object? value, FormulaContext ctx) {
    if (value == null) return 0;
    if (value is! String || value.length > 255) return _invalid;
    ctx.budget?.spendText(value.length);
    final roman = value.trim().toUpperCase();
    if (roman.isEmpty) return 0;
    if (!_romanPattern.hasMatch(roman)) return _invalid;
    final negative = roman.startsWith('-');
    var sum = 0;
    var previous = 1001;
    var index = negative ? 1 : 0;
    while (index < roman.length) {
      final current = _romanDigits[roman[index++]]!;
      final next = index < roman.length ? _romanDigits[roman[index]]! : 0;
      final subtracts = next > current;
      if (subtracts && current * 2 >= next) return _invalid;
      final value = subtracts ? next - current : current;
      if (value > previous ||
          value == previous &&
              (subtracts || const {5, 50, 500}.contains(value))) {
        return _invalid;
      }
      if (subtracts) index++;
      sum += value;
      previous = value;
    }
    return negative ? -sum : sum;
  }

  static final _romanForms = List.generate(5, (form) {
    final digits = _romanDigits.entries.toList();
    final values = <({int number, String text})>[
      for (final digit in digits) (number: digit.value, text: digit.key),
    ];
    // Each form permits additional, smaller subtractors. Stop at classic
    // pairs for form 0 and exclude pairs that repeat a standalone value.
    for (var index = 0; index < digits.length; index++) {
      final high = digits[index];
      final classicDistance = index.isEven ? 2 : 1;
      final end = math.min(digits.length - 1, index + classicDistance + form);
      for (var next = index + 1; next <= end; next++) {
        final low = digits[next];
        if (low.value * 2 >= high.value) continue;
        values.add((number: high.value - low.value, text: low.key + high.key));
      }
    }
    return values..sort((a, b) => b.number.compareTo(a.number));
  });

  static Object _roman(Object? value, Object? form, FormulaContext ctx) {
    final number = _finiteNumber(value);
    final mode = switch (form) {
      true => 0.0,
      false => 4.0,
      _ => _finiteNumber(form),
    };
    if (number == null || mode == null) return _invalid;
    final whole = number.truncateToDouble();
    final wholeMode = mode.truncateToDouble();
    if (number < 0 || whole > 3999 || mode < 0 || wholeMode > 4) {
      return _invalid;
    }
    var remaining = whole.toInt();
    final result = StringBuffer();
    for (final metric in _romanForms[wholeMode.toInt()]) {
      while (remaining >= metric.number) {
        result.write(metric.text);
        remaining -= metric.number;
      }
    }
    ctx.budget?.spendText(result.length);
    return result.toString();
  }

  static final _binaryInput = RegExp(r'^[01]{1,10}$');
  static final _octalInput = RegExp(r'^[0-7]{1,10}$');
  static final _hexInput = RegExp(r'^[0-9A-Fa-f]{1,10}$');

  static Object _fromBase(Object? value, int radix, int capacity) {
    final text = switch (value) {
      null || '' || false => '0',
      true => '1',
      _ => formulaString(value),
    };
    final pattern = switch (radix) {
      2 => _binaryInput,
      8 => _octalInput,
      _ => _hexInput,
    };
    if (!pattern.hasMatch(text)) {
      return _numberError;
    }
    final number = int.parse(text, radix: radix);
    // Hexadecimal conversion uses signed 40-bit values, which exceed JS
    // bitwise width while still fitting exactly in ordinary JS arithmetic.
    return text.length == 10 && number >= capacity ~/ 2
        ? number - capacity
        : number;
  }

  static Object _toBase(
    Object? value,
    Object? places,
    int radix,
    int capacity,
    FormulaContext ctx,
  ) {
    final number = _finiteNumber(value);
    if (number == null) return _invalid;
    final whole = number.truncateToDouble();
    if (number < -capacity ~/ 2 || whole >= capacity ~/ 2) return _numberError;
    final digits = places == null
        ? null
        : _finiteNumber(places)?.truncateToDouble();
    if (places != null && digits == null) return _invalid;
    if (digits != null && (digits < 1 || digits > 10)) return _numberError;
    final integer = whole.toInt();
    final magnitude = integer < 0 ? integer + capacity : integer;
    final text = magnitude.toRadixString(radix).toUpperCase();
    if (integer < 0 || digits == null) {
      ctx.budget?.spendText(text.length);
      return text;
    }
    if (digits < text.length) return _numberError;
    final width = digits.toInt();
    ctx.budget?.spendText(width);
    return text.padLeft(width, '0');
  }
}
