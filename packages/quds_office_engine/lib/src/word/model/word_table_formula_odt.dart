part of 'word_table_formulas.dart';

/// Fixed decimal formats shared by native Word fields and ODF number styles.
typedef OdtFormulaNumberStyle = ({
  bool decimalComma,
  bool grouped,
  int integerDigits,
  int decimalPlaces,
  String suffix,
});

extension OdtFormulaNumberStyleInfo on OdtFormulaNumberStyle {
  String? get currencyCode => WordTableOdtFormulas.currencyCodes[suffix.trim()];

  String get valueType => suffix.trim() == '%'
      ? 'percentage'
      : currencyCode != null
      ? 'currency'
      : 'float';

  String get styleElement =>
      valueType == 'float' ? 'number-style' : '$valueType-style';

  bool matchesValueMetadata(String? type, String? currency) =>
      type == valueType &&
      (currency == currencyCode ||
          (currencyCode != null && currency == suffix.trim()));
}

/// The shared subset of Word fields and LibreOffice Writer's ODF dialect.
abstract final class WordTableOdtFormulas {
  static const namespace = 'http://openoffice.org/2004/writer';
  static const numberNamespace =
      'urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0';
  static const currencyCodes = {
    r'$': 'USD',
    '€': 'EUR',
    '£': 'GBP',
    '¥': 'JPY',
  };

  // Writer's COUNT counts nonempty cells. Word's counts numeric values.
  static const _sharedAggregates = {'SUM', 'AVERAGE', 'MIN', 'MAX', 'PRODUCT'};
  static const _sharedScalars = {'ABS', 'SIGN', 'INT'};
  static final _nonSpace = RegExp(r'\S');
  static final _whiteSpace = RegExp(r'\s');
  static final _reference = RegExp(
    r'<([A-Za-z]{1,3}[1-9][0-9]{0,8}(?::[A-Za-z]{1,3}[1-9][0-9]{0,8})?)>',
  );
  static final _writerCell = RegExp(r'^([A-Za-z]+)([0-9]+)$');
  static final _range = RegExp(
    r'(?:R[1-9][0-9]*C[1-9][0-9]*|[A-Z]+[1-9][0-9]*)\s*:\s*(?:R[1-9][0-9]*C[1-9][0-9]*|[A-Z]+[1-9][0-9]*)',
  );
  static final _odtToken = RegExp(
    r'\s*(?:[0-9]+(?:\.[0-9]*)?(?:E[+-]?[0-9]+)?|\.[0-9]+(?:E[+-]?[0-9]+)?|[A-Z]+|==|!=|<=|>=|[-+*/^%()|<>])',
    caseSensitive: false,
  );
  static const _writerComparison = {
    '=': 'EQ',
    '<>': 'NEQ',
    '<': 'L',
    '<=': 'LEQ',
    '>': 'G',
    '>=': 'GEQ',
  };
  static const _wordComparison = {
    'EQ': '=',
    '==': '=',
    'NEQ': '<>',
    '!=': '<>',
    'L': '<',
    '<': '<',
    'LEQ': '<=',
    '<=': '<=',
    'G': '>',
    '>': '>',
    'GEQ': '>=',
    '>=': '>=',
  };
  static final _wordRound = RegExp(
    r'^ROUND\s*\((.+)[,;]\s*([+-]?\s*[0-9]{1,2})\s*\)$',
  );
  static final _writerRound = RegExp(
    r'\bROUND\s+([+-]?\s*[0-9]{1,2})$',
    caseSensitive: false,
  );
  static final _writerSquareRoot = RegExp(
    r'^SQRT(?=\s|\()\s*(.+)$',
    caseSensitive: false,
  );
  static final _wordSquareRoot = RegExp(r'^(.+?)\s*\^\s*(?:0\.50*|\.50*)$');
  static final _wordLogicalCall = RegExp(r'^(AND|OR|NOT)\s*\((.*)\)$');
  static final _writerLogical = RegExp(
    r'[()]|\b(?:AND|OR)\b',
    caseSensitive: false,
  );
  static final _writerNot = RegExp(
    r'^NOT(?=\s|\()\s*(.+)$',
    caseSensitive: false,
  );
  static final _parenthesis = RegExp(r'[()]');
  static const _translationDepth = 32;

  static RegExpMatch? _topLevelLogicalOperator(String source) {
    var depth = 0;
    RegExpMatch? operator;
    for (final match in _writerLogical.allMatches(source)) {
      switch (match[0]) {
        case '(':
          depth++;
        case ')':
          depth--;
        default:
          if (depth != 0) continue;
          if (operator != null) return null;
          operator = match;
      }
    }
    return operator;
  }

  static List<String> _wordArguments(String source, _FormulaSyntax syntax) {
    final parts = <String>[];
    var depth = 0;
    var start = 0;
    for (final match in syntax.lexer.allMatches(source)) {
      final token = match[0]!.trimLeft();
      if (token == '(') depth++;
      if (token == ')') depth--;
      if (depth == 0 && (token == ',' || token == ';')) {
        parts.add(source.substring(start, match.start).trim());
        start = match.end;
      }
    }
    parts.add(source.substring(start).trim());
    return parts;
  }

  static int? _roundPlaces(String number) {
    final places = int.parse(number.replaceAll(_whiteSpace, ''));
    return places >= -20 && places <= 20 ? places : null;
  }

  static bool _singleGroup(String expression) {
    if (!expression.startsWith('(') || !expression.endsWith(')')) return false;
    var depth = 0;
    for (final match in _parenthesis.allMatches(expression)) {
      if (match[0] == '(') {
        depth++;
      } else if (--depth == 0) {
        return match.end == expression.length;
      }
    }
    return false;
  }

  static OdtFormulaNumberStyle? _numberStyle(_FormulaPicture picture) {
    // Word prefixes the currency sign to the signed number. Writer places
    // the sign first. Both display a signed number before a suffix.
    if (picture.prefix.isNotEmpty) return null;
    final percent = picture.percentSuffix;
    final core = picture.pattern.substring(
      0,
      picture.pattern.length - percent.length,
    );
    final parts = core.split('.');
    if (parts.length == 2 && parts.last.contains('#')) return null;
    final grouped = parts.first == '#,##0';
    return (
      decimalComma: picture.comma,
      grouped: grouped,
      integerDigits: grouped ? 1 : parts.first.length,
      decimalPlaces: parts.length == 2 ? parts.last.length : 0,
      suffix: percent.isEmpty ? picture.suffix : percent,
    );
  }

  static String _numberPicture(OdtFormulaNumberStyle style) {
    final integer = style.grouped
        ? (style.decimalComma ? '#.##0' : '#,##0')
        : '0' * style.integerDigits;
    final fractional = style.decimalPlaces == 0
        ? ''
        : '${style.decimalComma ? ',' : '.'}${'0' * style.decimalPlaces}';
    return '$integer$fractional${style.suffix}';
  }

  /// Converts a native ODF cache and number style back to a Word formula.
  /// The displayed result must agree with the numeric cache.
  static String? importFormattedCode(
    String code,
    OdtFormulaNumberStyle style,
    double value,
    String display,
  ) {
    final raw = _numberPicture(style);
    final picture = _FormulaPicture.parse(raw);
    if (!value.isFinite ||
        picture == null ||
        WordTableFormulas._renderPicture(value, picture) != display) {
      return null;
    }
    return '$code \\# "$raw"';
  }

  static bool _hasMerges(WmlTable table) => table.rows.any(
    (row) => row.cells.any(
      (cell) => cell.gridSpan > 1 || cell.vMerge != WmlVMerge.none,
    ),
  );

  /// Translates editable fields with numeric caches, keyed by their cell.
  static Map<
    WmlTableCell,
    ({String expression, double cache, OdtFormulaNumberStyle? numberStyle})
  >
  export(WmlTable table, {WmlFieldNumberSeparators? separators}) {
    // ODT has no matching document-wide separator settings. Preserve the
    // cached result when source-cell values are interpreted as decimal comma.
    if (separators?.decimal == ',' ||
        !WordTable.supportsGridAddressing(table)) {
      return const {};
    }
    final allowRanges = !_hasMerges(table);
    final candidates =
        <
          (int, int),
          ({
            String expression,
            double cache,
            String code,
            OdtFormulaNumberStyle? numberStyle,
          })
        >{};
    final calculation = _Calculation(table, separators: separators);
    var unlockedFields = 0;
    for (final (row, record) in table.rows.indexed) {
      for (final (column, cell) in record.cells.indexed) {
        final run = WordTableFormulas.field(cell);
        if (run == null || run.fieldLocked) continue;
        unlockedFields++;
        if (cell.vMerge == WmlVMerge.cont ||
            run.hyperlink != null ||
            run.inlineVisual != null ||
            run.noteRefId != null ||
            run.commentIds.isNotEmpty) {
          continue;
        }
        final paragraph = cell.blocks.single as WmlParagraph;
        if (paragraph.inlines.length != 1) continue;
        final code = WordTableFormulas._code(paragraph, run)!;
        final parsed = _FormulaInstruction.parse(code);
        if (parsed == null) continue;
        final picture = parsed.picture;
        final style = picture == null ? null : _numberStyle(picture);
        if (picture != null && style == null) continue;
        final expression = _toOdt(
          parsed.expression,
          calculation,
          row,
          column,
          allowRanges: allowRanges,
        );
        if (expression == null) continue;
        final value = calculation.result((row, column), code);
        if (value == null || !value.isFinite) continue;
        final cache = picture == null
            ? double.tryParse(run.text)
            : WordTableFormulas._renderPicture(value, picture) == run.text
            ? value
            : null;
        if (cache == null || !cache.isFinite) continue;
        candidates[(row, column)] = (
          expression: expression,
          cache: cache,
          code: code,
          numberStyle: style,
        );
      }
    }
    // Recheck dependencies against the set eligible for active exchange.
    // An omitted field poisons its dependents, even through other formulas.
    final exchange = candidates.length < unlockedFields
        ? _Calculation(
            table,
            separators: separators,
            editableFields: candidates.keys.toSet(),
          )
        : null;
    return {
      for (final MapEntry(key: (row, column), value: candidate)
          in candidates.entries)
        if (exchange == null ||
            exchange.result((row, column), candidate.code)?.isFinite == true)
          table.rows[row].cells[column]: (
            expression: candidate.expression,
            cache: candidate.cache,
            numberStyle: candidate.numberStyle,
          ),
    };
  }

  static String? _toOdt(
    String source,
    _Calculation calculation,
    int row,
    int column, {
    bool allowRound = true,
    bool allowRanges = true,
    int nesting = 0,
  }) {
    if (nesting >= _translationDepth) return null;
    final syntax = _FormulaSyntax.forExpression(source, calculation.separators);
    if (allowRound) {
      final logical = _wordLogicalCall.firstMatch(source);
      if (logical != null) {
        final operator = logical[1]!;
        final parts = _wordArguments(logical[2]!, syntax);
        final unary = operator == 'NOT';
        if (parts.length != (unary ? 1 : 2) ||
            parts.any((part) => part.isEmpty)) {
          return null;
        }
        final operands = <String>[];
        for (final part in parts) {
          final argument = _singleGroup(part)
              ? part.substring(1, part.length - 1).trim()
              : part;
          final operand = _toOdt(
            argument,
            calculation,
            row,
            column,
            allowRanges: allowRanges,
            nesting: nesting + 1,
          );
          if (operand == null) return null;
          operands.add('( $operand )');
        }
        return unary ? 'NOT ${operands.single}' : operands.join(' $operator ');
      }
    }
    if (_wordSquareRoot.firstMatch(source) case final root?) {
      final base = root[1]!.trimRight();
      final grouped = _singleGroup(base);
      // An ungrouped unary minus applies after the power in Word.
      final unsignedNumber =
          !base.startsWith('-') && _Calculation._number(base) != null;
      if (grouped || unsignedNumber || calculation._cell(base) != null) {
        final argument = _toOdt(
          grouped ? base.substring(1, base.length - 1).trim() : base,
          calculation,
          row,
          column,
          allowRound: false,
          allowRanges: allowRanges,
          nesting: nesting + 1,
        );
        if (argument != null) return 'SQRT ( $argument )';
      }
    }
    final round = allowRound ? _wordRound.firstMatch(source) : null;
    if (round != null) {
      final places = _roundPlaces(round[2]!);
      if (places == null) return null;
      final argument = _toOdt(
        round[1]!,
        calculation,
        row,
        column,
        allowRound: false,
        allowRanges: allowRanges,
        nesting: nesting + 1,
      );
      return argument == null ? null : '( $argument ) ROUND $places';
    }
    final lexer = syntax.lexer;
    final result = <String>[];
    var depth = 0;
    int? comparison;
    var offset = 0;
    while (offset < source.length) {
      final start = source.indexOf(_nonSpace, offset);
      if (start < 0) break;
      if (_range.matchAsPrefix(source, start) case final range?) {
        if (!allowRanges) return null;
        final endpoints = range[0]!.replaceAll(_whiteSpace, '').split(':');
        final first = calculation._cell(endpoints.first);
        final last = calculation._cell(endpoints.last);
        if (first == null || last == null) return null;
        result.add('<${_writerAddress(first)}:${_writerAddress(last)}>');
        offset = range.end;
        continue;
      }
      final match = lexer.matchAsPrefix(source, start);
      if (match == null) return null;
      final token = syntax.normalizeToken(match[0]!);
      offset = match.end;
      if (token == '(') depth++;
      if (token == ')') depth--;
      if (calculation._cell(token) case final coordinate?) {
        // Writer names the visible box by its ordinal within this row.
        // Word references every grid slot, including aliases of a merge.
        result.add('<${_writerAddress(calculation._grid.owner(coordinate))}>');
      } else if (_FormulaExpression._wholeBands.contains(token)) {
        if (!allowRanges) return null;
        // Writer ranges include the current field cell. Split the range on
        // either side of it to keep the ODT calculation free of self-reference.
        final ranges = token == 'R'
            ? [
                if (column > 0) ((row, 0), (row, column - 1)),
                if (column + 1 < calculation.columns)
                  ((row, column + 1), (row, calculation.columns - 1)),
              ]
            : [
                if (row > 0) ((0, column), (row - 1, column)),
                if (row + 1 < calculation.rows)
                  ((row + 1, column), (calculation.rows - 1, column)),
              ];
        if (ranges.isEmpty) return null;
        result.add(ranges.map(_rangeAddress).join(' | '));
      } else if (_FormulaExpression._directions.contains(token)) {
        if (!allowRanges) return null;
        final range = switch (token) {
          'ABOVE' when row > 0 => ((0, column), (row - 1, column)),
          'BELOW' when row + 1 < calculation.rows => (
            (row + 1, column),
            (calculation.rows - 1, column),
          ),
          'LEFT' when column > 0 => ((row, 0), (row, column - 1)),
          'RIGHT' when column + 1 < calculation.columns => (
            (row, column + 1),
            (row, calculation.columns - 1),
          ),
          _ => null,
        };
        if (range == null) return null;
        result.add(_rangeAddress(range));
      } else if (_sharedAggregates.contains(token)) {
        result.add(token == 'AVERAGE' ? 'MEAN' : token);
      } else if (_sharedScalars.contains(token)) {
        result.add(token);
      } else if (_writerComparison[token] case final operator?) {
        if (depth != 0 || comparison != null || !allowRound) return null;
        comparison = result.length;
        result.add(operator);
      } else if (token == ',' || token == ';') {
        result.add('|');
      } else if (!_appendArithmetic(result, token)) {
        return null;
      }
    }
    if (comparison != null) {
      // Writer compares at multiplication precedence. Group each Word
      // operand so arithmetic completes before the comparison in Writer.
      String grouped(Iterable<String> tokens) {
        final operand = tokens.join(' ');
        return _singleGroup(operand) ? operand : '( $operand )';
      }

      final left = grouped(result.take(comparison));
      final right = grouped(result.skip(comparison + 1));
      return '$left ${result[comparison]} $right';
    }
    return result.join(' ');
  }

  /// Decodes the local, numeric subset of Writer's formula dialect.
  static String? importExpression(String expression) {
    if (expression.length > 4096) return null;
    final source = expression.trim();
    final body = _fromOdt(source);
    if (body == null) return null;
    final code = '=$body';
    return _FormulaInstruction.parse(code) == null ? null : code;
  }

  static String? _writerOperand(
    String source,
    int nesting, {
    bool allowRound = true,
  }) {
    final operand = source.trim();
    if (_singleGroup(operand)) {
      return _fromOdt(
        operand.substring(1, operand.length - 1).trim(),
        allowRound: allowRound,
        nesting: nesting + 1,
      );
    }
    if (_Calculation._number(operand) != null ||
        (_reference.stringMatch(operand) == operand &&
            !operand.contains(':'))) {
      return _fromOdt(operand, allowRound: allowRound, nesting: nesting + 1);
    }
    return null;
  }

  static String? _fromOdt(
    String source, {
    bool allowRound = true,
    int nesting = 0,
  }) {
    if (nesting >= _translationDepth) return null;
    if (allowRound) {
      if (_topLevelLogicalOperator(source) case final logical?) {
        final left = _writerOperand(
          source.substring(0, logical.start),
          nesting,
        );
        final right = _writerOperand(source.substring(logical.end), nesting);
        if (left == null || right == null) return null;
        return '${logical[0]!.toUpperCase()}($left,$right)';
      }
      if (_writerNot.firstMatch(source) case final not?) {
        final operand = _writerOperand(not[1]!, nesting);
        return operand == null ? null : 'NOT($operand)';
      }
    }
    if (_writerSquareRoot.firstMatch(source) case final root?) {
      final operand = _writerOperand(root[1]!, nesting, allowRound: false);
      return operand == null ? null : '($operand)^0.5';
    }
    final round = allowRound ? _writerRound.firstMatch(source) : null;
    if (round != null) {
      final places = _roundPlaces(round[1]!);
      if (places == null) return null;
      final base = source.substring(0, round.start).trimRight();
      final translated = _writerOperand(base, nesting, allowRound: false);
      return translated == null ? null : 'ROUND($translated,$places)';
    }
    final shorthand = RegExp(
      r'^(SUM|MEAN|MIN|MAX|PRODUCT|ABS|SIGN|INT)\s+([^(]+)$',
      caseSensitive: false,
    ).firstMatch(source);
    if (shorthand != null &&
        shorthand[2]!.split('|').every((part) {
          final argument = part.trim();
          return _reference.stringMatch(argument) == argument ||
              _Calculation._number(argument) != null;
        })) {
      source = '${shorthand[1]}(${shorthand[2]})';
    }
    final result = <String>[];
    var depth = 0;
    int? comparison;
    var offset = 0;
    while (offset < source.length) {
      final start = source.indexOf(_nonSpace, offset);
      if (start < 0) break;
      if (_reference.matchAsPrefix(source, start) case final reference?) {
        result.add(
          reference[1]!.split(':').map(_wordAddressFromWriter).join(':'),
        );
        offset = reference.end;
        continue;
      }
      final match = _odtToken.matchAsPrefix(source, start);
      if (match == null) return null;
      offset = match.end;
      final token = match[0]!.trim().toUpperCase();
      if (token == '(') depth++;
      if (token == ')') depth--;
      if (token == 'MEAN') {
        result.add('AVERAGE');
      } else if (token == '|') {
        result.add(',');
      } else if (_sharedAggregates.contains(token) ||
          _sharedScalars.contains(token)) {
        result.add(token);
      } else if (_wordComparison[token] case final operator?) {
        if (depth != 0 || comparison != null || !allowRound) return null;
        comparison = result.length;
        result.add(operator);
      } else if (!_appendArithmetic(result, _nativeOperators[token] ?? token)) {
        return null;
      }
    }
    if (comparison != null &&
        (!_comparisonOperand(result.take(comparison)) ||
            !_comparisonOperand(result.skip(comparison + 1)))) {
      return null;
    }
    return result
        .join(' ')
        .replaceAllMapped(RegExp(r'\s*([(),])\s*'), (match) => match[1]!);
  }

  static bool _comparisonOperand(Iterable<String> tokens) {
    if (tokens.length == 1) {
      final token = tokens.single;
      return WordTableFormulas._address.hasMatch(token) ||
          _Calculation._number(token) != null;
    }
    return _singleGroup(tokens.join(' '));
  }

  static const _nativeOperators = {
    'ADD': '+',
    'SUB': '-',
    'MUL': '*',
    'DIV': '/',
    'POW': '^',
    'PHD': '%',
  };
  static final _functionName = RegExp(r'^[A-Z]+$');

  static bool _appendArithmetic(List<String> tokens, String token) {
    final last = tokens.lastOrNull ?? '';
    if (token == '%') {
      // Writer consumes this suffix in the numeric-literal production.
      if (_Calculation._number(last) == null) return false;
    } else if (token == '^') {
      if (!_canPowerBase(tokens, last)) return false;
    } else if (!'+-*/()'.contains(token) &&
        _Calculation._number(token) == null) {
      return false;
    }
    tokens.add(token);
    return true;
  }

  static bool _canPowerBase(List<String> tokens, String last) {
    if (last != ')') {
      return _Calculation._number(last) != null ||
          WordTableFormulas._address.hasMatch(last) ||
          (last.startsWith('<') && !last.contains(':'));
    }
    // Writer accepts a grouped expression before a power. Its prefix
    // functions use a different production unless explicitly grouped.
    var depth = 0;
    for (var i = tokens.length - 1; i >= 0; i--) {
      if (tokens[i] == ')') depth++;
      if (tokens[i] == '(' && --depth == 0) {
        return i == 0 || !_functionName.hasMatch(tokens[i - 1]);
      }
    }
    return false;
  }

  /// Resolves imported box names and validates the resulting Word fields.
  static bool resolveImportedFields(WmlTable table, List<(int, int)> fields) {
    if (fields.isEmpty) return true;
    if (!WordTable.supportsGridAddressing(table)) return false;
    final hasMerges = _hasMerges(table);
    final calculation = _Calculation(table);
    if (hasMerges) {
      // Translate every field before evaluating any of their dependencies.
      for (final (row, column) in fields) {
        final run = WordTableFormulas.field(table.rows[row].cells[column]);
        final code = run?.fieldInstruction;
        if (code == null) return false;
        final switchStart = code.indexOf('\\');
        final expression = code.substring(
          1,
          switchStart < 0 ? null : switchStart,
        );
        final source = _FormulaSyntax.forExpression(expression, null);
        final translated = StringBuffer('=');
        var offset = 0;
        for (final match in source.lexer.allMatches(expression)) {
          final token = match[0]!.trimLeft();
          if (!WordTableFormulas._address.hasMatch(token)) continue;
          final box = calculation._cell(token);
          if (box == null ||
              box.$2 >= calculation._grid.bands[box.$1].length ||
              table.rows[box.$1].cells[box.$2].vMerge == WmlVMerge.cont) {
            return false;
          }
          final gridColumn = calculation._grid.bands[box.$1][box.$2].start;
          translated.write(
            expression.substring(offset, match.end - token.length),
          );
          translated.write(_address((box.$1, gridColumn)));
          offset = match.end;
        }
        translated.write(expression.substring(offset));
        if (switchStart >= 0) translated.write(code.substring(switchStart));
        run!.fieldInstruction = translated.toString().trimRight();
      }
    }
    return fields.every((position) {
      final (row, column) = position;
      final cell = table.rows[row].cells[column];
      if (cell.vMerge == WmlVMerge.cont) return false;
      final run = WordTableFormulas.field(cell);
      if (run == null) return false;
      final code = WordTableFormulas._code(
        cell.blocks.single as WmlParagraph,
        run,
      )!;
      // Writer can recalculate a range correctly on open and then save a
      // different cached result when the table contains covered positions.
      if (hasMerges) {
        final parsed = _FormulaInstruction.parse(code);
        if (parsed == null ||
            _toOdt(
                  parsed.expression,
                  calculation,
                  row,
                  column,
                  allowRanges: false,
                ) ==
                null) {
          return false;
        }
      }
      return calculation.result(position, code) != null;
    });
  }

  static String _rangeAddress(((int, int), (int, int)) range) {
    final first = _writerAddress(range.$1);
    final last = _writerAddress(range.$2);
    return first == last ? '<$first>' : '<$first:$last>';
  }

  static const _wordLetters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  static const _writerLetters = '${_wordLetters}abcdefghijklmnopqrstuvwxyz';

  static String _wordAddressFromWriter(String name) {
    final match = _writerCell.firstMatch(name)!;
    var column = 0;
    for (final letter in match[1]!.split('')) {
      column =
          column * _writerLetters.length + _writerLetters.indexOf(letter) + 1;
    }
    return _address((int.parse(match[2]!) - 1, column - 1));
  }

  static String _writerAddress((int, int) position) =>
      _address(position, alphabet: _writerLetters);

  static String _address(
    (int, int) position, {
    String alphabet = _wordLetters,
  }) {
    final (row, column) = position;
    var index = column + 1;
    var letters = '';
    while (index > 0) {
      index--;
      letters = alphabet[index % alphabet.length] + letters;
      index ~/= alphabet.length;
    }
    return '$letters${row + 1}';
  }
}
