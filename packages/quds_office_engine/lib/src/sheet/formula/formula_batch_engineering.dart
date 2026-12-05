part of 'formula_functions.dart';

abstract final class _BatchEngineering {
  static const functions = {
    'BIN2HEX',
    'BIN2OCT',
    'OCT2BIN',
    'OCT2DEC',
    'OCT2HEX',
    'HEX2BIN',
    'HEX2OCT',
    'BITAND',
    'BITOR',
    'BITXOR',
    'BITLSHIFT',
    'BITRSHIFT',
  };

  static const _bases = {
    'BIN': (2, 1024),
    'OCT': (8, 1073741824),
    'HEX': (16, 1099511627776),
  };
  static const _maxWord = 281474976710655;
  static final _maxWordBig = BigInt.from(_maxWord);
  static const _valueError = FormulaErrorValue('#VALUE!');
  static const _numberError = FormulaErrorValue('#NUM!');
  static const _notAvailable = FormulaErrorValue('#N/A');

  static Object call(String name, List<FormulaNode> args, FormulaContext ctx) {
    final bitwise = name.startsWith('BIT');
    final maximum = name == 'OCT2DEC' ? 1 : 2;
    if (args.length < (bitwise ? 2 : 1) || args.length > maximum) {
      return _valueError;
    }
    final values = [for (final arg in args) evaluateArrayOperand(arg, ctx)];
    final unsupported = FormulaErrorValue.unsupportedIn(values);
    if (unsupported != null) return unsupported;

    Object evaluate(Object? value, Object? optional) {
      if (value is FormulaErrorValue) return value;
      if (optional is FormulaErrorValue) return optional;
      if (bitwise) return _bitwise(name, value, optional);

      final (radix, capacity) = _bases[name.substring(0, 3)]!;
      final decoded = _BatchConversion._fromBase(value, radix, capacity);
      if (decoded is! int || name == 'OCT2DEC') return decoded;
      final (targetRadix, targetCapacity) = _bases[name.substring(4)]!;
      return _BatchConversion._toBase(
        decoded,
        optional,
        targetRadix,
        targetCapacity,
        ctx,
      );
    }

    final left = values[0];
    final right = values.elementAtOrNull(1);
    if (!values.any((value) => value is FormulaSpill || value is List)) {
      return evaluate(left, right);
    }

    final leftRows = _arrayRows(left);
    final rightRows = _arrayRows(right);
    final height = math.max(leftRows.length, rightRows.length);
    final width = math.max(
      leftRows.firstOrNull?.length ?? 0,
      rightRows.firstOrNull?.length ?? 0,
    );
    Object? at(List<List<Object?>> rows, int row, int column) {
      final r = rows.length == 1 ? 0 : row;
      final c = rows.firstOrNull?.length == 1 ? 0 : column;
      return r < rows.length && c < rows[r].length ? rows[r][c] : _notAvailable;
    }

    return _BatchArrays._grid(
      ctx,
      height,
      width,
      (r, c) => evaluate(at(leftRows, r, c), at(rightRows, r, c)),
    );
  }

  static bool _validWord(double value) =>
      value >= 0 && value <= _maxWord && value.truncateToDouble() == value;

  static Object _bitwise(String name, Object? value, Object? argument) {
    final left = _BatchConversion._finiteNumber(value);
    final right = _BatchConversion._finiteNumber(argument);
    if (left == null || right == null) return _valueError;
    if (!_validWord(left)) return _numberError;

    // JavaScript bitwise operators on numbers only retain 32 bits. BigInt
    // retains the full 48-bit word and any intermediate shift overflow.
    final word = BigInt.from(left);
    if (name == 'BITLSHIFT' || name == 'BITRSHIFT') {
      final distance = right.truncateToDouble();
      if (distance.abs() > 53) return _numberError;
      final shift = distance.toInt() * (name == 'BITLSHIFT' ? 1 : -1);
      final result = shift >= 0 ? word << shift : word >> -shift;
      return result <= _maxWordBig ? result.toInt() : _numberError;
    }

    if (!_validWord(right)) return _numberError;
    final other = BigInt.from(right);
    return switch (name) {
      'BITAND' => (word & other).toInt(),
      'BITOR' => (word | other).toInt(),
      _ => (word ^ other).toInt(),
    };
  }
}
