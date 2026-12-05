part of 'word_table_formulas.dart';

class _FormulaInstruction {
  const _FormulaInstruction(this.expression, this.picture);

  final String expression;
  final _FormulaPicture? picture;

  static final _instruction = RegExp(
    r'^=([^\\]+?)(?:\s*\\#\s*(?:"([^"]+)"|(\S+)))?(?:\s*\\\*\s+MERGEFORMAT)?$',
    caseSensitive: false,
  );

  static _FormulaInstruction? parse(String source) {
    if (source.length > 2048) return null;
    final match = _instruction.firstMatch(source.trim());
    if (match == null) return null;
    final raw = match[2] ?? match[3];
    final picture = raw == null ? null : _FormulaPicture.parse(raw);
    if (raw != null && picture == null) return null;
    return _FormulaInstruction(match[1]!.trim().toUpperCase(), picture);
  }
}

class _FormulaPicture {
  const _FormulaPicture(this.pattern, this.comma, this.prefix, this.suffix);

  final String pattern;
  final bool comma;
  final String prefix;
  final String suffix;

  String get percentSuffix => pattern.endsWith(' %')
      ? ' %'
      : pattern.endsWith('%')
      ? '%'
      : '';

  static final _parts = RegExp(r'^([$€£¥] ?)?([#0.,]+(?: ?%)?)( ?[$€£¥])?$');
  static final _dot = RegExp(
    r'^(?:0{1,8}|#,##0)(?:\.(?:0{1,8}#{0,8}|#{1,8}))?(?: ?%)?$',
  );
  static final _comma = RegExp(
    r'^(?:0{1,8}|#\.##0)(?:,(?:0{1,8}#{0,8}|#{1,8}))?(?: ?%)?$',
  );
  static final _separators = RegExp(r'[.,]');

  static _FormulaPicture? parse(String source) {
    final match = _parts.firstMatch(source);
    if (match == null) return null;
    final prefix = match[1] ?? '';
    final core = match[2]!;
    final suffix = match[3] ?? '';
    if (prefix.isNotEmpty && suffix.isNotEmpty) return null;
    if ((prefix.isNotEmpty || suffix.isNotEmpty) && core.endsWith('%')) {
      return null;
    }
    if (_dot.hasMatch(core)) {
      return _FormulaPicture(core, false, prefix, suffix);
    }
    if (!_comma.hasMatch(core)) return null;
    final pattern = core.replaceAllMapped(
      _separators,
      (match) => match[0] == ',' ? '.' : ',',
    );
    return _FormulaPicture(pattern, true, prefix, suffix);
  }
}

// Unconfigured documents keep the established dot-decimal syntax and
// accept both list separators. A comma in a calculation with no function
// calls is unambiguously a decimal mark.
class _FormulaSyntax {
  const _FormulaSyntax(this.decimal, this.list);

  final String decimal;
  final String? list;

  static final _commaNumber = RegExp(r'(?:[0-9],|,[0-9])');
  static final _functionCall = RegExp(r'[A-Z_][A-Z0-9_]*\s*\(');

  factory _FormulaSyntax.forExpression(
    String source,
    WmlFieldNumberSeparators? settings,
  ) {
    if (settings != null) {
      final decimal = settings.decimal == ',' && settings.list != ','
          ? ','
          : '.';
      return _FormulaSyntax(
        decimal,
        settings.list == ';' || decimal == ',' ? ';' : ',',
      );
    }
    if (_commaNumber.hasMatch(source) && !_functionCall.hasMatch(source)) {
      return const _FormulaSyntax(',', ';');
    }
    return const _FormulaSyntax('.', null);
  }

  static final _lexers = <(String, String?), RegExp>{};

  RegExp get lexer => _lexers.putIfAbsent((decimal, list), () {
    final point = RegExp.escape(decimal);
    final number = '(?:[0-9]+(?:$point[0-9]*)?|$point[0-9]+)';
    final separators = list ?? ',;';
    return RegExp(
      '\\s*(?:$number(?:E[+-]?[0-9]+)?|[A-Z_][A-Z0-9_]*|<=|>=|<>|[-+*/^%=<>():$separators])',
    );
  });

  String normalizeToken(String token) =>
      decimal == ',' ? token.replaceFirst(',', '.') : token;
}

/// Parses scalar arithmetic. Aggregate arguments also accept native grid
/// ranges and relative directions, which can yield several numeric values.
class _FormulaExpression {
  _FormulaExpression(this.calculation, this.position, this.source, this.syntax);

  final _Calculation calculation;
  final (int, int) position;
  final String source;
  final _FormulaSyntax syntax;
  static const _directions = {'ABOVE', 'BELOW', 'LEFT', 'RIGHT'};
  static const _wholeBands = {'R', 'C'};
  static const _functions = {
    'SUM',
    'COUNT',
    'AVERAGE',
    'MIN',
    'MAX',
    'PRODUCT',
  };

  static const _scalarArity = {
    'ABS': 1,
    'SIGN': 1,
    'INT': 1,
    'ROUND': 2,
    'MOD': 2,
    'AND': 2,
    'OR': 2,
    'NOT': 1,
  };

  static final _name = RegExp(r'^[A-Z_][A-Z0-9_]{0,39}$');

  static const _comparisons = {'=', '<>', '<', '<=', '>', '>='};

  final _tokens = <String>[];
  var _index = 0;
  var _evaluating = true;

  String get _current => _index < _tokens.length ? _tokens[_index] : '';
  String get _next => _lookAhead(1);
  String _lookAhead(int offset) =>
      _index + offset < _tokens.length ? _tokens[_index + offset] : '';

  static bool _qualified(String name, String address) =>
      _name.hasMatch(name) && WordTableFormulas._rowColumn.hasMatch(address);

  static bool _endsArgument(String token) =>
      token == ',' || token == ';' || token == ')';

  double parse() {
    final lexer = syntax.lexer;
    var offset = 0;
    while (offset < source.length) {
      final match = lexer.matchAsPrefix(source, offset);
      if (match == null) throw const FormatException('Invalid formula token');
      _tokens.add(syntax.normalizeToken(match[0]!.trim()));
      offset = match.end;
    }
    final result = _comparison();
    if (_index != _tokens.length) {
      throw const FormatException('Unexpected formula token');
    }
    return result;
  }

  double _comparison() {
    final left = _sum();
    final op = _current;
    if (!_comparisons.contains(op)) return left;
    _index++;
    final right = _sum();
    if (!left.isFinite || !right.isFinite) return double.nan;
    final result = switch (op) {
      '=' => left == right,
      '<>' => left != right,
      '<' => left < right,
      '<=' => left <= right,
      '>' => left > right,
      _ => left >= right,
    };
    return result ? 1 : 0;
  }

  double _sum() {
    var value = _product();
    while (_current == '+' || _current == '-') {
      final op = _current;
      _index++;
      final right = _product();
      value = op == '+' ? value + right : value - right;
    }
    return value;
  }

  double _product() {
    var value = _unary();
    while (_current == '*' || _current == '/') {
      final op = _current;
      _index++;
      final right = _unary();
      value = !value.isFinite || !right.isFinite
          ? double.nan
          : op == '*'
          ? value * right
          : right == 0
          ? double.nan
          : value / right;
    }
    return value;
  }

  double _unary() {
    var sign = 1;
    while (_current == '+' || _current == '-') {
      if (_current == '-') sign = -sign;
      _index++;
    }
    return sign * _power();
  }

  double _power() {
    var base = _primary();
    if (_take('%')) base /= 100;
    if (!_take('^')) return base;
    if (calculation._depth.level >= 64) {
      throw const _FormulaLimit();
    }
    calculation._depth.level++;
    try {
      final exponent = _unary();
      return base.isFinite && exponent.isFinite
          ? math.pow(base, exponent).toDouble()
          : double.nan;
    } finally {
      calculation._depth.level--;
    }
  }

  double _primary() {
    if (calculation._depth.level >= 64) {
      throw const _FormulaLimit();
    }
    calculation._depth.level++;
    try {
      if (_take('(')) {
        final value = _comparison();
        _expect(')');
        return value;
      }
      final token = _current;
      if (token.isEmpty) throw const FormatException('Missing formula value');
      _index++;
      if (_Calculation._number(token) case final number?) return number;
      if (_qualified(token, _current)) {
        final address = _currentAndAdvance();
        return _qualifiedValue(token, address);
      }
      if (token == 'TRUE' || token == 'FALSE') {
        if (_take('(')) _expect(')');
        return token == 'TRUE' ? 1 : 0;
      }
      if (token == 'IF') return _conditional();
      if (token == 'DEFINED') return _defined();
      if (_scalarArity[token] case final arity?) return _scalar(token, arity);
      if (_functions.contains(token)) return _aggregate(token);
      final coordinate = calculation._cell(token);
      if (coordinate != null) {
        return _evaluating
            ? calculation.referenceValue(coordinate) ?? double.nan
            : 0;
      }
      if (_name.hasMatch(token) &&
          !WordTableFormulas._address.hasMatch(token) &&
          !WordTableFormulas._rowColumn.hasMatch(token)) {
        if (!_evaluating && calculation.documentContext != null) return 0;
        if (calculation.bookmarkValue(token) case final value?) return value;
      }
      throw const FormatException('Unsupported formula value');
    } finally {
      calculation._depth.level--;
    }
  }

  double _scalar(String name, int arity) {
    _expect('(');
    final left = _comparison();
    var right = 0.0;
    if (arity == 2) {
      if (!_separator()) {
        throw FormatException('Expected a second $name argument');
      }
      right = _comparison();
    }
    _expect(')');
    if (!left.isFinite || !right.isFinite) return double.nan;
    return switch (name) {
      'ABS' => left.abs(),
      'SIGN' => left.sign,
      'INT' => left.truncateToDouble(),
      'ROUND' => _round(left, right),
      'MOD' => right == 0 ? double.nan : left.remainder(right),
      'NOT' => left == 0 ? 1 : 0,
      'AND' => left != 0 && right != 0 ? 1 : 0,
      'OR' => left != 0 || right != 0 ? 1 : 0,
      _ => throw StateError('Unknown scalar function: $name'),
    };
  }

  static double _round(double value, double places) {
    // Word truncates the precision even when it is supplied as a fraction.
    final integerPlaces = places.truncateToDouble();
    if (value == 0 || integerPlaces > 324) return value;
    if (integerPlaces < -308) return 0;
    final precision = integerPlaces.toInt();
    // Round the same 15 significant decimal digits used for display. Doing
    // this in decimal avoids a binary multiplication nudging 1.005 below
    // its halfway point. The retained digits fit exactly in a Dart integer.
    final parts = value.abs().toStringAsExponential(14).split('e');
    final digits = parts[0].replaceAll('.', '');
    final keep = int.parse(parts[1]) + precision + 1;
    if (keep >= digits.length) return value;
    if (keep < 0) return 0;
    final whole = keep == 0 ? 0 : int.parse(digits.substring(0, keep));
    final rounded = whole + (digits.codeUnitAt(keep) >= 53 ? 1 : 0);
    return double.parse(
      '${value.isNegative ? '-' : ''}${rounded}e${-precision}',
    );
  }

  double _qualifiedValue(String name, String address) {
    if (!_evaluating) return 0;
    final target = calculation.bookmarkedTable(name);
    final coordinate = target?._cell(address);
    return coordinate == null
        ? double.nan
        : target!.referenceValue(coordinate) ?? double.nan;
  }

  double _defined() {
    _expect('(');
    final name = _current;
    if (_qualified(name, _next) && _lookAhead(2) == ')') {
      final address = _next;
      _index += 3;
      return _qualifiedValue(name, address).isFinite ? 1 : 0;
    }
    if (_next == ')' &&
        _name.hasMatch(name) &&
        name != 'TRUE' &&
        name != 'FALSE') {
      _index += 2;
      if (!_evaluating) return 0;
      if (calculation._cell(name) case final coordinate?) {
        return calculation.referenceValue(coordinate)?.isFinite == true ? 1 : 0;
      }
      if (WordTableFormulas._address.hasMatch(name) ||
          WordTableFormulas._rowColumn.hasMatch(name)) {
        return 0;
      }
      return calculation.bookmarkValue(name) != null ? 1 : 0;
    }
    final value = _comparison();
    _expect(')');
    return value.isFinite ? 1 : value;
  }

  double _conditional() {
    _expect('(');
    final condition = _comparison();
    if (!_separator()) throw const FormatException('Expected an IF argument');
    final valid = condition.isFinite;
    final whenTrue = _branch(valid && condition != 0);
    if (!_separator()) throw const FormatException('Expected an IF argument');
    final whenFalse = _branch(valid && condition == 0);
    _expect(')');
    if (!valid) return double.nan;
    return condition != 0 ? whenTrue : whenFalse;
  }

  double _branch(bool active) {
    final before = _evaluating;
    _evaluating = before && active;
    try {
      // Parse both branches while skipping reference evaluation in the
      // inactive branch, including cycles and expensive aggregate ranges.
      return _comparison();
    } finally {
      _evaluating = before;
    }
  }

  bool _separator() => _take(',') || _take(';');

  double _aggregate(String name) {
    _expect('(');
    final values = <double>[];
    do {
      final token = _current;
      final qualified =
          (_qualified(token, _next) ||
              (_name.hasMatch(token) &&
                  WordTableFormulas._numberedBand.hasMatch(_next))) &&
          (_lookAhead(2) == ':' || _endsArgument(_lookAhead(2)));
      if (qualified) {
        _index++;
        final first = _currentAndAdvance();
        final last = _take(':') ? _currentAndAdvance() : first;
        final band = WordTableFormulas._numberedBand.firstMatch(first);
        final validEnd = band == null
            ? WordTableFormulas._rowColumn.hasMatch(last)
            : WordTableFormulas._numberedBand.firstMatch(last)?[1] == band[1];
        if (!validEnd) {
          throw const FormatException('Invalid bookmarked table range');
        }
        if (!_evaluating) continue;
        final target = calculation.bookmarkedTable(token);
        final cells = target?._qualifiedRange(
          first,
          last,
          skip: identical(target, calculation) ? position : null,
        );
        if (cells == null) {
          values.add(double.nan);
        } else {
          _collectValues(target!, cells, values);
        }
      } else if (_directions.contains(token) ||
          _next == ':' ||
          (_endsArgument(_next) &&
              (_wholeBands.contains(token) ||
                  calculation._cell(token) != null))) {
        _index++;
        final argument = _take(':') ? '$token:${_currentAndAdvance()}' : token;
        final cells = calculation._cells(argument, position);
        if (cells == null) throw const FormatException('Invalid formula range');
        if (_evaluating) _collectValues(calculation, cells, values);
      } else {
        values.add(_comparison());
      }
    } while (_separator());
    _expect(')');
    if (values.any((value) => !value.isFinite)) return double.nan;
    final total = values.fold(0.0, (sum, value) => sum + value);
    return switch (name) {
      'SUM' => total,
      'COUNT' => values.length.toDouble(),
      _ when values.isEmpty => double.nan,
      'AVERAGE' => total / values.length,
      'MIN' => values.reduce(math.min),
      'MAX' => values.reduce(math.max),
      _ => values.fold<double>(1, (a, b) => a * b),
    };
  }

  static void _collectValues(
    _Calculation source,
    Iterable<(int, int)> cells,
    List<double> values,
  ) {
    for (final coordinate in cells) {
      if (source.value(coordinate) case final number?) {
        // Drain the syntax of the remaining operands after an error.
        values.add(number);
        if (!number.isFinite) break;
      }
    }
  }

  String _currentAndAdvance() {
    final token = _current;
    if (token.isEmpty) throw const FormatException('Missing formula address');
    _index++;
    return token;
  }

  bool _take(String token) {
    if (_current != token) return false;
    _index++;
    return true;
  }

  void _expect(String token) {
    if (!_take(token)) throw FormatException('Expected $token in formula');
  }
}
